//
//  PhotoFolderModel.swift
//  Imagin Raw
//
//  Created by Cristian Baluta on 10.06.2026.
//

import SwiftUI
import Combine

@MainActor
final class FolderContentModel: ObservableObject {
    let isLoadingSubject = CurrentValueSubject<Bool, Never>(false)
    var photos: Binding<[PhotoItem]>!
    private var isLoadingMetadata: Bool = false {
        didSet {
            isLoadingSubject.send(isLoadingMetadata)
        }
    }

    private let folder: FolderItem
    private let includeSubfolders: Bool
    private let exifQueue = OperationQueue()
    private var photosWithExifsBuffer: [PhotoItem] = []

    init(folder: FolderItem, includeSubfolders: Bool) {
        self.folder = folder
        self.includeSubfolders = includeSubfolders
    }

    deinit {
        exifQueue.cancelAllOperations()
        RCLog("🗑️ PhotosModel deallocated for: \(folder.url.lastPathComponent)")
    }

    func loadPhotos() {
        RCLog("Load photos (basic info) for: \(folder.url.lastPathComponent)")
        let fm = FileManager.default

        // Collect the folders to scan: the main folder, plus first-level
        // subfolders when includeSubfolders is true.
        var foldersToScan: [URL] = [folder.url]

        if includeSubfolders {
            let subfolders = (try? fm.contentsOfDirectory(
                at: folder.url,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )) ?? []

            let subDirectories = subfolders.filter { url in
                (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            }
            foldersToScan.append(contentsOf: subDirectories)
        }

        // Analyze the files and split by category, across all scanned folders.
        var images: [URL] = []
        var acrLookup: Set<String> = Set()
        var jpgLookup: [String: String] = [:]  // baseName -> companion file extension (jpg, heic, hif, ...)
        var xmpLookup: Set<String> = Set()

        for folderURL in foldersToScan {
            let files = (try? fm.contentsOfDirectory(
                at: folderURL,
                includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            )) ?? []

            let rawBaseNames = Set(
                files
                    .filter { FilesExtensions.isRawImageFile($0) }
                    .map { $0.deletingPathExtension().lastPathComponent }
            )

            for file in files {
                let ext = file.pathExtension.lowercased()
                let baseName = file.deletingPathExtension().lastPathComponent

                if FilesExtensions.isImageFile(file) ||
                    FilesExtensions.isMovieFile(file) ||
                    FilesExtensions.isAffinityFile(file) {

                    if FilesExtensions.isRawCounterpartFile(file) {
                        if rawBaseNames.contains(baseName) {
                            jpgLookup[baseName] = ext
                        } else {
                            images.append(file)
                        }
                    } else {
                        images.append(file)
                    }
                } else if ext == "xmp" {
                    xmpLookup.insert(baseName)
                } else if ext == "acr" {
                    acrLookup.insert(baseName)
                } else if ext == "nc" {
                    images.append(file)
                } else if ext == "stl" {
                    images.append(file)
                }
            }
        }

        // Create PhotoItems with basic info only - no XMP or rating yet
        let basicPhotos = images
            .sorted(by: { $0.path < $1.path })
            .map { imageFile in
                let baseName = imageFile.deletingPathExtension().lastPathComponent
                // TODO: why do we request the resources again?
                let resValues = try? imageFile.resourceValues(forKeys: [.creationDateKey,
                                                                        .contentModificationDateKey,
                                                                        .fileSizeKey])
                // dateCreated is not reliable
                let dateCreated = resValues?.creationDate ?? Date()
                let dateModified = resValues?.contentModificationDate
                let size = resValues?.fileSize as? Int

                let hasACR = acrLookup.contains(baseName)
                let companionImageExt = jpgLookup[baseName]
                let hasXMP = xmpLookup.contains(baseName)

                return PhotoItem(id: UUID(),
                                 url: imageFile,
                                 path: imageFile.path,
                                 dateCreated: dateCreated,
                                 dateModified: dateModified,
                                 hasACR: hasACR,
                                 companionImageExt: companionImageExt,
                                 hasXMP: hasXMP,
                                 fileSizeBytes: Int64(size ?? 0),
                                 state: PhotoStateStore.shared.state(for: imageFile.path))
            }

        photos.wrappedValue = basicPhotos

        loadLocalExifs()
    }

    func reloadPhotos() {
        exifQueue.cancelAllOperations()
        loadPhotos()
    }

    /// Surgically adds, removes, or reloads the batch of photos identified by their file URLs,
    /// without re-scanning the whole folder. Removals are applied synchronously; additions and
    /// modifications load EXIF asynchronously. `completion` is called on the main actor once
    /// every change has been written to `photos` (the caller should filter/sort then).
    func applyFileSystemChanges(at urls: [URL], completion: @escaping @MainActor () -> Void) {
        let group = PendingWorkGroup(completion: completion)

        for url in urls {
            guard FileManager.default.fileExists(atPath: url.path) else {
                // File gone — remove it
                photos.wrappedValue.removeAll { $0.url == url }
                continue
            }
            guard FilesExtensions.isImageFile(url) || FilesExtensions.isMovieFile(url) else {
                continue
            }
            group.startOne()
            if let photo = photos.wrappedValue.first(where: { $0.url == url }) {
                // File already known - reload its exif
                let op = LoadExifOperation(photo: photo, forceReloadExif: true) { [weak self] updated in
                    Task { @MainActor in
                        // Look up by id: the index may have changed while EXIF was loading
                        if let self, let idx = self.photos.wrappedValue.firstIndex(where: { $0.id == updated.id }) {
                            self.photos.wrappedValue[idx] = updated
                        }
                        group.finishOne()
                    }
                }
                exifQueue.addOperation(op)
            } else {
                let resValues = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey])
                let hasXMP = FileManager.default.fileExists(atPath: url.deletingPathExtension().appendingPathExtension("xmp").path)
                let companionImageExt: String? = FilesExtensions.isRawImageFile(url)
                    ? FilesExtensions.rawCounterpartExtensions.first { ext in
                        FileManager.default.fileExists(atPath: url.deletingPathExtension().appendingPathExtension(ext).path)
                    }
                    : nil
                let newPhoto = PhotoItem(id: UUID(),
                                         url: url,
                                         path: url.path,
                                         dateCreated: resValues?.creationDate ?? Date(),
                                         dateModified: resValues?.contentModificationDate,
                                         hasACR: false,
                                         companionImageExt: companionImageExt,
                                         hasXMP: hasXMP,
                                         xmp: nil,
                                         exif: nil,
                                         fileSizeBytes: Int64(resValues?.fileSize ?? 0),
                                         state: PhotoStateStore.shared.state(for: url.path))
                // Load the exif for the new photo
                let op = LoadExifOperation(photo: newPhoto, forceReloadExif: true) { [weak self] updatedPhoto in
                    Task { @MainActor [weak self] in
                        if let self {
                            // The same file may have been reported again while EXIF was loading
                            if let idx = self.photos.wrappedValue.firstIndex(where: { $0.url == updatedPhoto.url }) {
                                self.photos.wrappedValue[idx] = updatedPhoto
                            } else if FileManager.default.fileExists(atPath: updatedPhoto.url.path) {
                                // Skip if the file was removed while EXIF was loading
                                self.photos.wrappedValue.append(updatedPhoto)
                            }
                        }
                        group.finishOne()
                    }
                }
                exifQueue.addOperation(op)
            }
        }
        group.finishScheduling()
    }

    func applyFileSystemChange(at url: URL) {
        applyFileSystemChanges(at: [url]) {}
    }

    private func loadLocalExifs() {
        let startTime = Date()
        isLoadingMetadata = true
        photosWithExifsBuffer = []

        exifQueue.maxConcurrentOperationCount = ProcessInfo.processInfo.activeProcessorCount
        exifQueue.qualityOfService = .userInitiated
        RCLog("Start loading exifs using \(exifQueue.maxConcurrentOperationCount) threads")

        let totalCount = photos.wrappedValue.count

        for photo in photos.wrappedValue {
            let op = LoadExifOperation(photo: photo) { [weak self] photoWithExif in
                Task { @MainActor [weak self] in
                    self?.photosWithExifsBuffer.append(photoWithExif)
                }
            }
            exifQueue.addOperation(op)
        }
        exifQueue.addBarrierBlock { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else {
                    return
                }
                RCLog("Finish loaded exifs \(self.photosWithExifsBuffer.count) from \(totalCount) in \(String(format: "%.3f", Date().timeIntervalSince(startTime)))s")
                self.photos.wrappedValue = self.photosWithExifsBuffer
                self.photosWithExifsBuffer = []
                self.isLoadingMetadata = false
            }
        }
    }

    func reloadMetadata(forSidecar sidecarURL: URL, completion: @escaping (() -> Void)) {
        let baseName = sidecarURL.deletingPathExtension().lastPathComponent

        // Find the matching photo by base filename (strip extension from both)
        guard let idx = photos.wrappedValue.firstIndex(where: {
            URL(fileURLWithPath: $0.path).deletingPathExtension().lastPathComponent == baseName
        }) else {
            RCLog("⚠️ reloadMetadata: no photo found for sidecar \(baseName)")
            return
        }

        let photo = photos.wrappedValue[idx]

        let op = LoadExifOperation(photo: photo, forceReloadExif: true) { [weak self] photoWithExif in
            Task { @MainActor [weak self] in
                RCLog("🔄 reloadMetadata: updating photo at idx \(idx) for sidecar \(baseName)")
                self?.photos.wrappedValue[idx] = photoWithExif
                completion()
            }
        }
        exifQueue.addOperation(op)
    }
}

/// Counts asynchronous work items and calls `completion` once all of them have finished
/// (or right after scheduling if there was nothing to wait for).
@MainActor
private final class PendingWorkGroup {
    private var pending = 0
    private var isSchedulingDone = false
    private var completion: (@MainActor () -> Void)?

    init(completion: @escaping @MainActor () -> Void) {
        self.completion = completion
    }

    func startOne() {
        pending += 1
    }

    func finishOne() {
        pending -= 1
        callCompletionIfDone()
    }

    func finishScheduling() {
        isSchedulingDone = true
        callCompletionIfDone()
    }

    private func callCompletionIfDone() {
        guard isSchedulingDone, pending == 0, let completion else { return }
        self.completion = nil
        completion()
    }
}
