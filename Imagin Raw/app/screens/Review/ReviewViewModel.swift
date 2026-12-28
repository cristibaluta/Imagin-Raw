//
//  ReviewViewModel.swift
//  Imagin Raw
//

import SwiftUI
import SwiftXMP

@MainActor
class ReviewViewModel: ObservableObject {
    @Published var photos: [PhotoItem] = []
    @Published var isZoomed = false
    @Published var syncedMousePosition = CGPoint(x: 0.5, y: 0.5)
    @Published var fullResImages: [String: IRImage] = [:]
    @Published var fullResLoading: Set<String> = []
    @Published var hoveredPhotoId: UUID? = nil {
        didSet {
            // The highlight follows the mouse, so the focused photo is always the one actions apply to.
            // Otherwise a stale hover would win over the arrow key navigation.
            if let id = hoveredPhotoId, usesPhotoFocus, focusedId != id, mouseMovedSinceFocusChange {
                focusedId = id
            }
        }
    }

    // Photos appearing under a still pointer (new page) also report a hover, which must not steal the focus.
    // Only a pointer that actually moved since the last keyboard / page navigation moves the focus.
    private var focusMouseAnchor = CGPoint.zero

    private var mouseLocation: CGPoint {
        #if os(macOS)
        NSEvent.mouseLocation
        #else
        .zero
        #endif
    }

    private var mouseMovedSinceFocusChange: Bool {
        let p = mouseLocation
        return abs(p.x - focusMouseAnchor.x) > 2 || abs(p.y - focusMouseAnchor.y) > 2
    }
    /// Page of the displayed photos when reviewing a page of the selection, nil otherwise
    @Published var pageInfo: PageInfo?

    @Published private var focusedId: UUID? = nil
    private enum FocusEdge { case first, last }
    private var pendingFocus: FocusEdge? = nil

    let previewsManager: PhotoCacheManager
    private let fullResManager: PhotoCacheManager

    var group: DuplicateGroup = DuplicateGroup(photos: [], distance: 0)
    var groupIndex: Int = 0
    var totalGroups: Int = 0

    var onRatingChanged: ((PhotoItem, Int) -> Void)? = nil
    var onApprove: ((PhotoItem) -> Void)? = nil
    var onMarkForDeletion: ((PhotoItem) -> Void)? = nil
    var onRemove: ((PhotoItem) -> Void)? = nil
    var onNavigate: ((Int) -> Void)? = nil
    var onPageChange: ((Int) -> Void)? = nil
    var isPageReview = false

    init(previewsCacheManager: PhotoCacheManager, fullResCacheManager: PhotoCacheManager) {
        self.previewsManager = previewsCacheManager
        self.fullResManager = fullResCacheManager
    }

    func setup(with reviewGroupItem: ReviewGroupItem) {
        focusMouseAnchor = mouseLocation
        self.group = reviewGroupItem.group
        self.photos = reviewGroupItem.group.photos
        self.groupIndex = reviewGroupItem.index
        self.totalGroups = reviewGroupItem.totalGroups
        self.onRatingChanged = reviewGroupItem.onRatingChanged
        self.onApprove = reviewGroupItem.onApprove
        self.onMarkForDeletion = reviewGroupItem.onMarkForDeletion
        self.onNavigate = reviewGroupItem.onNavigate
        self.isPageReview = reviewGroupItem.isPageReview
        // Keep the focus when the same photos are shown again, otherwise start at the edge we came from
        if let id = focusedId, pendingFocus == nil, photos.contains(where: { $0.id == id }) {
            return
        }
        focusedId = (pendingFocus == .last ? photos.last : photos.first)?.id
        pendingFocus = nil
    }

    var hoveredPhoto: PhotoItem? {
        guard let id = hoveredPhotoId else {
            return nil
        }
        return photos.first { $0.id == id }
    }

    var similarity: Int {
        max(0, min(100, Int(((1.0 - Double(group.distance)) * 100).rounded())))
    }

    var isPortrait: Bool {
        guard let first = photos.first,
              let w = first.exif?.width,
              let h = first.exif?.height else {
            return true
        }
        return h > w
    }

    var nrOfColumns: Int {
        (isPortrait && photos.count >= 3) ? 3 : 2
    }

    // MARK: - Zoom

    func toggleZoom() {
        isZoomed.toggle()
        if isZoomed {
            loadAllFullRes()
        }
    }

    private func loadAllFullRes() {
        for photo in photos {
            guard fullResImages[photo.path] == nil else {
                continue
            }
            fullResLoading.insert(photo.path)
            Task {
                let image = await fullResManager.getImage(for: photo)
                self.fullResLoading.remove(photo.path)
                if let image {
                    self.fullResImages[photo.path] = image
                }
            }
        }
    }

    // MARK: - Actions

    func handleRating(_ rating: Int, for photo: PhotoItem) {
        onRatingChanged?(photo, rating)
        let oldXmp = photo.xmp
        let newXmp = XmpMetadata(label: oldXmp?.label,
                                 rating: rating,
                                 creator: oldXmp?.creator,
                                 rights: oldXmp?.rights,
                                 createDate: oldXmp?.createDate,
                                 modifyDate: oldXmp?.modifyDate,
                                 cameraModel: oldXmp?.cameraModel,
                                 lens: oldXmp?.lens,
                                 focalLength: oldXmp?.focalLength,
                                 aperture: oldXmp?.aperture,
                                 shutterSpeed: oldXmp?.shutterSpeed,
                                 iso: oldXmp?.iso,
                                 exposureBias: oldXmp?.exposureBias,
                                 hasEdits: oldXmp?.hasEdits ?? false)
        let newPhoto = PhotoItem(id: photo.id,
                                 url: photo.url,
                                 path: photo.path,
                                 dateCreated: photo.dateCreated,
                                 dateModified: photo.dateModified,
                                 hasACR: photo.hasACR,
                                 companionImageExt: photo.companionImageExt,
                                 hasGainMap: photo.hasGainMap,
                                 hasXMP: photo.hasXMP,
                                 xmp: newXmp,
                                 exif: photo.exif,
                                 fileSizeBytes: photo.fileSizeBytes,
                                 state: photo.state)
        updateLocalPhoto(newPhoto)
    }

    func handleApprove(for photo: PhotoItem) {
        onApprove?(photo)
        let oldXmp = photo.xmp
        let isApproved = oldXmp?.label == "Approved"
        let newXmp = XmpMetadata(label: isApproved ? nil : "Approved",
                                 rating: oldXmp?.rating,
                                 creator: oldXmp?.creator,
                                 rights: oldXmp?.rights,
                                 createDate: oldXmp?.createDate,
                                 modifyDate: oldXmp?.modifyDate,
                                 cameraModel: oldXmp?.cameraModel,
                                 lens: oldXmp?.lens,
                                 focalLength: oldXmp?.focalLength,
                                 aperture: oldXmp?.aperture,
                                 shutterSpeed: oldXmp?.shutterSpeed,
                                 iso: oldXmp?.iso,
                                 exposureBias: oldXmp?.exposureBias,
                                 hasEdits: oldXmp?.hasEdits ?? false)
        let newPhoto = PhotoItem(id: photo.id,
                                 url: photo.url,
                                 path: photo.path,
                                 dateCreated: photo.dateCreated,
                                 dateModified: photo.dateModified,
                                 hasACR: photo.hasACR,
                                 companionImageExt: photo.companionImageExt,
                                 hasGainMap: photo.hasGainMap,
                                 hasXMP: photo.hasXMP,
                                 xmp: newXmp,
                                 exif: photo.exif,
                                 fileSizeBytes: photo.fileSizeBytes,
                                 state: photo.state)
        updateLocalPhoto(newPhoto)
    }

    /// The photo actions apply to: the hovered one, otherwise the focused one (photo by photo navigation).
    var activeTarget: PhotoItem? {
        focusedPhoto ?? hoveredPhoto
    }

    /// The active photo, or all photos when there is none (mouse outside any photo, no focus).
    var targetPhotos: [PhotoItem] {
        if let photo = activeTarget {
            return [photo]
        }
        return photos
    }

    /// Picks up rating/label/state changes of the displayed photos from the latest `allPhotos`,
    /// so changes made from anywhere (joystick, grid, keyboard) show up while reviewing.
    func refreshMetadata(from allPhotos: [PhotoItem]) {
        guard !photos.isEmpty else {
            return
        }
        let ids = Set(photos.map(\.id))
        var latest: [UUID: PhotoItem] = [:]
        for p in allPhotos where ids.contains(p.id) {
            latest[p.id] = p
        }
        let updated = photos.map { latest[$0.id] ?? $0 }
        if updated != photos {
            photos = updated
        }
    }

    func rateTargets(_ rating: Int) {
        for photo in targetPhotos {
            handleRating(rating, for: photo)
        }
    }

    func approveTargets() {
        let targets = targetPhotos
        let allApproved = targets.allSatisfy { $0.xmp?.label == "Approved" }
        for photo in targets where allApproved || photo.xmp?.label != "Approved" {
            handleApprove(for: photo)
        }
    }

    func toggleDeleteTargets() {
        let targets = targetPhotos
        let allRejected = targets.allSatisfy { $0.state == .rejected }
        for photo in targets where allRejected || photo.state != .rejected {
            handleToggleDelete(for: photo)
        }
    }

    /// Removes the photo from the review (and from the selection when reviewing a page), keeping at least one photo.
    func handleRemove(for photo: PhotoItem) {
        guard photos.count > 1 else {
            return
        }
        if isPageReview {
            onRemove?(photo)
        }
        let removedIndex = photos.firstIndex { $0.id == photo.id }
        photos.removeAll { $0.id == photo.id }
        if focusedId == photo.id {
            let idx = min(removedIndex ?? 0, photos.count - 1)
            focusedId = photos.indices.contains(idx) ? photos[idx].id : nil
        }
        if hoveredPhotoId == photo.id {
            hoveredPhotoId = nil
        }
    }

    func handleToggleDelete(for photo: PhotoItem) {
        onMarkForDeletion?(photo)
        let newState: PhotoState = photo.state == .rejected ? .none : .rejected
        let newPhoto = PhotoItem(id: photo.id,
                                 url: photo.url,
                                 path: photo.path,
                                 dateCreated: photo.dateCreated,
                                 dateModified: photo.dateModified,
                                 hasACR: photo.hasACR,
                                 companionImageExt: photo.companionImageExt,
                                 hasGainMap: photo.hasGainMap,
                                 hasXMP: photo.hasXMP,
                                 xmp: photo.xmp,
                                 exif: photo.exif,
                                 fileSizeBytes: photo.fileSizeBytes,
                                 state: newState)
        updateLocalPhoto(newPhoto)
    }

    var showsPagination: Bool {
        isPageReview ? (pageInfo?.count ?? 0) > 1 : totalGroups > 1
    }

    var paginationText: String {
        if isPageReview, let info = pageInfo {
            return "Page \(info.index + 1) of \(info.count)"
        }
        return "\(groupIndex + 1) of \(totalGroups)"
    }

    var canNavigateLeft: Bool {
        isPageReview ? (pageInfo?.index ?? 0) > 0 : groupIndex > 0
    }

    var canNavigateRight: Bool {
        if isPageReview {
            guard let info = pageInfo else {
                return false
            }
            return info.index < info.count - 1
        }
        return groupIndex < totalGroups - 1
    }

    // MARK: - Photo focus

    /// True when the arrow keys move a focus highlight between the photos of a page.
    /// Not used for a single photo, nor for duplicate groups.
    var usesPhotoFocus: Bool {
        isPageReview && photos.count > 1 && appPrefs.bool(.reviewNavigatePhotos)
    }

    var focusedPhotoId: UUID? {
        usesPhotoFocus ? focusedId : nil
    }

    private var focusedPhoto: PhotoItem? {
        guard usesPhotoFocus, let id = focusedId else {
            return nil
        }
        return photos.first { $0.id == id }
    }

    /// Arrow key: moves the focus to the previous photo, or to the previous page after the first one.
    func stepLeft() {
        step(-1)
    }

    /// Arrow key: moves the focus to the next photo, or to the next page after the last one.
    func stepRight() {
        step(1)
    }

    private func step(_ direction: Int) {
        focusMouseAnchor = mouseLocation
        guard usesPhotoFocus else {
            direction < 0 ? navigateLeft() : navigateRight()
            return
        }
        let current = photos.firstIndex { $0.id == focusedId } ?? (direction < 0 ? photos.count : -1)
        let next = current + direction
        if photos.indices.contains(next) {
            focusedId = photos[next].id
        } else if direction < 0 ? canNavigateLeft : canNavigateRight {
            pendingFocus = direction < 0 ? .last : .first
            onPageChange?(direction)
        }
    }

    func navigateLeft() {
        guard canNavigateLeft else {
            return
        }
        if isPageReview {
            onPageChange?(-1)
        } else {
            onNavigate?(groupIndex - 1)
        }
    }

    func navigateRight() {
        guard canNavigateRight else {
            return
        }
        if isPageReview {
            onPageChange?(1)
        } else {
            onNavigate?(groupIndex + 1)
        }
    }

    // MARK: - Private

    private func updateLocalPhoto(_ photo: PhotoItem) {
        if let idx = photos.firstIndex(where: { $0.id == photo.id }) {
            Task {
                photos[idx] = photo
            }
        }
    }
}
