//
//  PhotoMetadataService.swift
//  Imagin Raw
//
//  Handles all rating, label, and delete-state mutations for PhotoItems.
//  Works for both RAW files (XMP sidecar) and JPEG/PNG/TIFF/HEIC (embedded metadata).
//

import Foundation
import SwiftXMP

@MainActor
class PhotoMetadataService {

    // Injected by the owner; updated whenever a new PhotosModel is created.
    weak var photosModel: PhotosModel?
    weak var fileSystemModel: FileSystemModel?
    /// Called after any mutation so the VM can refresh filteredPhotos.
    var onPhotoUpdated: (() -> Void)?

    // MARK: - Rating

    func applyRating(_ rating: Int, to photos: [PhotoItem]) {
        for photo in photos {
            let url = URL(fileURLWithPath: photo.path)
            if photo.isRaw {
                setPhotoRating(photo: photo, rating: rating)
            } else if JpegMetadataWriter.isSupported(url) {
                let existing = JpegMetadataWriter.readMetadata(from: url)
                let ok = JpegMetadataWriter.write(
                    JpegMetadataWriter.Metadata(rating: rating, label: existing.label), to: url)
                if ok {
                    updatePhoto(photo, xmp: xmpUpdating(photo, rating: rating,
                                                        label: existing.label ?? photo.xmp?.label))
                }
            }
        }
    }

    // MARK: - Label

    func applyLabel(_ label: String, to photos: [PhotoItem]) {
        for photo in photos {
            let url = URL(fileURLWithPath: photo.path)
            if photo.isRaw {
                createAndSaveXmpFile(for: photo, targetLabel: label)
            } else if JpegMetadataWriter.isSupported(url) {
                let existing = JpegMetadataWriter.readMetadata(from: url)
                let newLabel = (existing.label == label) ? "" : label
                let ok = JpegMetadataWriter.write(
                    JpegMetadataWriter.Metadata(rating: existing.rating, label: newLabel), to: url)
                if ok {
                    updatePhoto(photo, xmp: xmpUpdating(photo,
                                                        rating: existing.rating ?? photo.xmp?.rating,
                                                        label: newLabel.isEmpty ? nil : newLabel))
                }
            }
        }
    }

    func removeLabels(from photos: [PhotoItem]) {
        for photo in photos {
            let url = URL(fileURLWithPath: photo.path)
            if photo.isRaw {
                removeAnyLabel(for: photo)
            } else if JpegMetadataWriter.isSupported(url) {
                let existing = JpegMetadataWriter.readMetadata(from: url)
                let ok = JpegMetadataWriter.write(
                    JpegMetadataWriter.Metadata(rating: existing.rating, label: ""), to: url)
                if ok {
                    updatePhoto(photo, xmp: xmpUpdating(photo,
                                                        rating: existing.rating ?? photo.xmp?.rating,
                                                        label: nil))
                }
            }
        }
    }

    func toggleCopyState(for photos: [PhotoItem]) {
        for photo in photos {
            toggleCopyState(for: photo)
        }
    }

    func toggleRejectedState(for photos: [PhotoItem]) {
        for photo in photos {
            toggleRejectedState(for: photo)
        }
    }

    // MARK: - Internal model update

    func updatePhoto(_ photo: PhotoItem, xmp: XmpMetadata) {
        updatePhotoWithXmpMetadata(photo: photo, xmpMetadata: xmp)
    }

    // MARK: - Private RAW/XMP helpers

    private func setPhotoRating(photo: PhotoItem, rating: Int) {
        editSidecar(of: photo, createIfMissing: true) { metadata, isNew in
            metadata.rating = rating
            if isNew {
                metadata.label = photo.xmp?.label
            }
        }
    }

    /// Sets `targetLabel`, or removes it when the sidecar already has it.
    private func createAndSaveXmpFile(for photo: PhotoItem, targetLabel: String) {
        editSidecar(of: photo, createIfMissing: true) { metadata, isNew in
            metadata.label = (metadata.label == targetLabel) ? nil : targetLabel
            if isNew {
                metadata.rating = photo.xmp?.rating ?? 0
            }
        }
    }

    private func removeAnyLabel(for photo: PhotoItem) {
        editSidecar(of: photo, createIfMissing: false) { metadata, _ in
            metadata.label = nil
        }
    }

    /// Reads the photo's sidecar, applies `change`, saves it and updates the model.
    /// A missing sidecar is created when `createIfMissing` is set; an unreadable one is left untouched.
    /// When the result matches an empty template the sidecar is deleted instead.
    private func editSidecar(of photo: PhotoItem,
                             createIfMissing: Bool,
                             _ change: (_ metadata: inout XmpMetadata, _ isNew: Bool) -> Void) {
        let photoURL = URL(fileURLWithPath: photo.path)
        let dir = photoURL.deletingLastPathComponent()
        let name = photoURL.deletingPathExtension().lastPathComponent
        let xmpURL = dir.appendingPathComponent("\(name).xmp")

        var document: XMPDocument
        let isNew = !FileManager.default.fileExists(atPath: xmpURL.path)
        if isNew {
            guard createIfMissing else {
                return
            }
            document = XMPDocument.empty()
        } else {
            guard let data = try? Data(contentsOf: xmpURL),
                  let existing = try? XMPDocument(data: data) else {
                return
            }
            document = existing
        }
        change(&document.metadata, isNew)
        if isTemplate(document.metadata) {
            if !isNew {
                guard (try? FileManager.default.removeItem(at: xmpURL)) != nil else {
                    return
                }
            }
            updatePhotoWithXmpMetadata(photo: photo, xmpMetadata: nil, hasXMP: false)
            return
        }
        guard isNew || document.hasChanges else {
            return
        }
        guard (try? document.serialized().write(to: xmpURL, options: .atomic)) != nil else {
            return
        }
        updatePhotoWithXmpMetadata(photo: photo, xmpMetadata: document.metadata, hasXMP: true)
    }

    /// True when `metadata` has the same `XmpMetadata` fields as a new sidecar.
    /// Dates are ignored; rating 0 and an empty label count as unset.
    private func isTemplate(_ metadata: XmpMetadata) -> Bool {
        func normalized(_ m: XmpMetadata) -> XmpMetadata {
            var m = m
            m.createDate = nil
            m.modifyDate = nil
            if m.rating == 0 {
                m.rating = nil
            }
            if m.label?.isEmpty == true {
                m.label = nil
            }
            return m
        }
        return normalized(metadata) == normalized(XMPDocument.empty().metadata)
    }

    private func toggleCopyState(for photo: PhotoItem) {
        guard let photosModel,
              let idx = photosModel.photos.firstIndex(where: { $0.path == photo.path }) else {
            return
        }
        let cur = photosModel.photos[idx]
        let newState: PhotoState = cur.state == .copy ? .none : .copy
        PhotoStateStore.shared.set(newState, for: cur.stateKey)
        photosModel.photos[idx] = PhotoItem(id: cur.id,
                                            url: cur.url,
                                            path: cur.path,
                                            dateCreated: cur.dateCreated,
                                            dateModified: cur.dateModified,
                                            hasACR: cur.hasACR,
                                            companionImageExt: cur.companionImageExt,
                                            hasGainMap: cur.hasGainMap,
                                            hasXMP: cur.hasXMP,
                                            xmp: cur.xmp,
                                            exif: cur.exif,
                                            fileSizeBytes: cur.fileSizeBytes,
                                            state: newState)
        onPhotoUpdated?()
    }

    private func toggleRejectedState(for photo: PhotoItem) {
        guard let photosModel,
              let idx = photosModel.photos.firstIndex(where: { $0.path == photo.path }) else {
            return
        }
        let cur = photosModel.photos[idx]
        let newState: PhotoState = cur.state == .rejected ? .none : .rejected
        PhotoStateStore.shared.set(newState, for: cur.stateKey)
        photosModel.photos[idx] = PhotoItem(id: cur.id,
                                            url: cur.url,
                                            path: cur.path,
                                            dateCreated: cur.dateCreated,
                                            dateModified: cur.dateModified,
                                            hasACR: cur.hasACR,
                                            companionImageExt: cur.companionImageExt,
                                            hasGainMap: cur.hasGainMap,
                                            hasXMP: cur.hasXMP,
                                            xmp: cur.xmp,
                                            exif: cur.exif,
                                            fileSizeBytes: cur.fileSizeBytes,
                                            state: newState)
        onPhotoUpdated?()
    }

    /// `hasXMP` nil keeps the current value.
    private func updatePhotoWithXmpMetadata(photo: PhotoItem, xmpMetadata: XmpMetadata?, hasXMP: Bool? = nil) {
        guard let photosModel,
              let idx = photosModel.photos.firstIndex(where: { $0.path == photo.path }) else {
            return
        }
        let cur = photosModel.photos[idx]
        photosModel.photos[idx] = PhotoItem(id: photo.id,
                                            url: photo.url,
                                            path: photo.path,
                                            dateCreated: photo.dateCreated,
                                            dateModified: cur.dateModified,
                                            hasACR: cur.hasACR,
                                            companionImageExt: cur.companionImageExt,
                                            hasGainMap: cur.hasGainMap,
                                            hasXMP: hasXMP ?? cur.hasXMP,
                                            xmp: xmpMetadata,
                                            exif: cur.exif,
                                            fileSizeBytes: cur.fileSizeBytes,
                                            state: cur.state)
        onPhotoUpdated?()
    }

    // MARK: - XMP string helpers

    private func xmpUpdating(_ photo: PhotoItem, rating: Int?, label: String?) -> XmpMetadata {
        let e = photo.xmp
        return XmpMetadata(label: label,
                           rating: rating,
                           creator: e?.creator,
                           rights: e?.rights,
                           createDate: e?.createDate,
                           modifyDate: e?.modifyDate,
                           cameraModel: e?.cameraModel,
                           lens: e?.lens,
                           focalLength: e?.focalLength,
                           aperture: e?.aperture,
                           shutterSpeed: e?.shutterSpeed,
                           iso: e?.iso,
                           exposureBias: e?.exposureBias,
                           hasEdits: e?.hasEdits ?? false)
    }
}
