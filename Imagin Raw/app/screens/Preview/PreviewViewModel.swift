import SwiftUI
import Photos
import ImageIO
import RCPreferences

@MainActor
class PreviewViewModel: ObservableObject {

    @Published private(set) var photos: [PhotoItem]?
    @Published private(set) var images: [IRImage]?
    @Published private(set) var fullResImage: IRImage?
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingFullRes = false
    @Published private(set) var alignToTopLeft: Bool = appPrefs.bool(.alignToTopLeft)
    @Published private(set) var exifIsExpanded: Bool = appPrefs.bool(.exifExpanded)
    /// Session-only HDR switch (mirrors `HDRSettings`, never persisted).
    @Published private(set) var hdrEnabled: Bool = HDRSettings.shared.isEnabled
    /// Bumped when the HDR switch changes so the photo grid reloads its cells.
    @Published private(set) var imageReloadToken = 0
    @Published var showVideoEditor: Bool = false
    @Published var showPDFEditor: Bool = false
    @Published var exportJob: ExportJPEGJob? = nil
    @Published private(set) var isMultiZoomed = false
    @Published private(set) var isLoadingMultiFullRes = false
    /// Full resolution images of the displayed photos while zoomed, keyed by photo path
    @Published private(set) var multiFullRes: [String: IRImage] = [:]

    /// Called to enter review mode with the given photos. Set by AppState.
    var onReview: (([PhotoItem]) -> Void)?
    /// Called to move to the next (+1) / previous (-1) page of photos. Set by AppState.
    var onPageChange: ((Int) -> Void)?
    /// Photo currently under the mouse in the grid, nil when none. Key shortcuts target it.
    var hoveredPhoto: PhotoItem?
    /// Per-photo actions triggered from the hover overlay. Set by AppState.
    var onRatingChanged: ((PhotoItem, Int) -> Void)?
    var onApprove: ((PhotoItem) -> Void)?
    var onReject: ((PhotoItem) -> Void)?
    /// Removes a photo from the preview (deselects it) keeping the page size. Set by AppState.
    var onRemove: ((PhotoItem) -> Void)?

    /// Picks up rating/label/state changes of the displayed photos from the latest `allPhotos`.
    func refreshMetadata(from allPhotos: [PhotoItem]) {
        guard let photos, !photos.isEmpty else {
            return
        }
        let ids = Set(photos.map(\.id))
        var latest: [UUID: PhotoItem] = [:]
        for p in allPhotos where ids.contains(p.id) {
            latest[p.id] = p
        }
        let updated = photos.map { latest[$0.id] ?? $0 }
        if updated != photos {
            self.photos = updated
        }
    }
    /// Page of the displayed photos, nil when unknown.
    @Published var pageInfo: PageInfo?

    func startReview() {
        guard let photos, photos.count > 1 else {
            return
        }
        onReview?(photos)
    }

    let previewsCacheManager: PhotoCacheManager
    private let fullResCacheManager: PhotoCacheManager

    private var loadingTask: Task<Void, Never>?
    private var fullResTask: Task<Void, Never>?
    private var multiFullResTask: Task<Void, Never>?
    /// Photos still to prefetch, in priority order. Replaced (not cancelled) on every selection
    /// change, so a decode in progress keeps going while the user navigates quickly.
    private var prefetchQueue: [PhotoItem] = []
    /// Neighbours of the latest selection, moved to `prefetchQueue` once the navigation settles
    private var pendingPrefetchQueue: [PhotoItem] = []
    private var lastSelectionTime: CFAbsoluteTime = 0
    private var isRapidNavigation = false

    /// Selections closer than this are treated as continuous navigation (key held down)
    private static let rapidNavigationInterval: CFAbsoluteTime = 0.25
    /// How long the selection must stay still before decoding during continuous navigation:
    /// a bit more than the key repeat interval, so a held key never triggers a decode.
    private static var settleDelay: CFAbsoluteTime {
        #if os(macOS)
        return min(max(NSEvent.keyRepeatInterval, 0.03), 0.2) + 0.04
        #else
        return 0.12
        #endif
    }

    /// Loop draining `prefetchQueue`, one photo at a time, in parallel with the displayed photo
    private var prefetchWorker: Task<Void, Never>?
    /// Index of the previously displayed photo, used to detect the navigation direction
    private var lastPrefetchIndex: Int?

    /// How many previews to prepare in the navigation direction, and in the opposite one
    private let prefetchAhead = 3
    private let prefetchBehind = 1

    /// Grid thumbnails, shown as a placeholder while the preview loads
    private let thumbnailsCacheManager: PhotoCacheManager?

    init(previewsCacheManager: PhotoCacheManager,
         fullResCacheManager: PhotoCacheManager,
         thumbnailsCacheManager: PhotoCacheManager? = nil) {
        self.previewsCacheManager = previewsCacheManager
        self.fullResCacheManager = fullResCacheManager
        self.thumbnailsCacheManager = thumbnailsCacheManager
    }

    func loadPhotos(_ photos: [PhotoItem]) {
        // Nothing selected (e.g. an empty folder): there is nothing to load, show the shortcuts help
        guard !photos.isEmpty else {
            reset()
            return
        }
        self.photos = photos
        loadingTask?.cancel()

        // Multiple photos are loaded by the grid cells themselves
        guard photos.count <= 1 else {
            images = nil
            isLoading = false
            if isMultiZoomed {
                loadMultiFullRes()
            }
            return
        }
        exitMultiZoom()
        isLoading = true

        let selectionTime = CFAbsoluteTimeGetCurrent()
        // Selections this close together mean continuous navigation (e.g. an arrow key held down)
        let isRapid = selectionTime - lastSelectionTime < Self.rapidNavigationInterval
        lastSelectionTime = selectionTime
        isRapidNavigation = isRapid
        guard let photo = photos.first else {
            return
        }
        let previews = previewsCacheManager
        let thumbs = thumbnailsCacheManager
        let settleDelay = Self.settleDelay

        loadingTask = Task(priority: .userInitiated) { [weak self] in
            // 1. Ready without decoding the original: prefetched, decoded, in progress or in the JPEG caches
            if let ready = await previews.readyImageWithInfo(for: photo, includeEncodedCaches: true) {
                guard let self, !Task.isCancelled else {
                    Self.logCancelled(photo, selectionTime: selectionTime)
                    return
                }
                self.show(ready, for: photo, selectionTime: selectionTime)
                if isRapid {
                    // Prefetch only once the navigation stops
                    try? await Task.sleep(nanoseconds: UInt64(settleDelay * 1_000_000_000))
                    guard !Task.isCancelled else {
                        return
                    }
                    self.startPendingPrefetch()
                }
                return
            }

            // 2. Placeholder: the grid thumbnail, until the preview is ready
            if let thumbs, let thumb = await thumbs.readyImageWithInfo(for: photo, includeEncodedCaches: true)?.image {
                guard let self, !Task.isCancelled else {
                    Self.logCancelled(photo, selectionTime: selectionTime)
                    return
                }
                self.images = [thumb]
                RCLog("🖼️ [Preview] \(photo.url.lastPathComponent): thumbnail placeholder after \(Self.elapsedMs(since: selectionTime))")
            }

            // 3. While the selection moves fast, don't decode the photos the user is only passing through
            if isRapid {
                try? await Task.sleep(nanoseconds: UInt64(settleDelay * 1_000_000_000))
                guard !Task.isCancelled else {
                    RCLog("🖼️ [Preview] \(photo.url.lastPathComponent): skipped, passing through (continuous navigation)")
                    return
                }
            }
            self?.startPendingPrefetch()

            // 4. Generate from the original
            let result = await previews.getImageWithInfo(for: photo)
            guard let self, !Task.isCancelled else {
                Self.logCancelled(photo, selectionTime: selectionTime)
                return
            }
            self.show(result, for: photo, selectionTime: selectionTime)
        }
    }

    private func show(_ result: ImageLoadResult, for photo: PhotoItem, selectionTime: CFAbsoluteTime) {
        images = result.image.map { [$0] }
        isLoading = false

        let stateSetMs = Self.elapsedMs(since: selectionTime)
        var details = "source: \(result.origin.rawValue), cache manager: \(PhotoCacheManager.format(result.durationMs))"
        if result.joinedInFlight {
            details += result.joinedPrefetch ? ", joined in-progress PREFETCH" : ", joined in-progress load"
        }
        if photo.hasGainMap {
            details += ", HDR gain map"
        }
        // The next main run loop turn runs after SwiftUI has committed and drawn the new image
        DispatchQueue.main.async {
            RCLog("🖼️ [Preview] \(photo.url.lastPathComponent): click → state set \(stateSetMs), → displayed \(Self.elapsedMs(since: selectionTime)) | \(details)")
        }
    }

    private static func logCancelled(_ photo: PhotoItem, selectionTime: CFAbsoluteTime) {
        RCLog("🖼️ [Preview] \(photo.url.lastPathComponent): cancelled after \(elapsedMs(since: selectionTime)) (selection changed)")
    }

    /// Prepares the previews of the photos around the displayed one, so navigating to them
    /// shows them from memory. Prioritizes the navigation direction and runs in parallel with the
    /// displayed photo. During continuous navigation it waits until the selection settles, so the
    /// CPU isn't busy decoding photos the user only passes through.
    func prefetchNeighbours(of photos: [PhotoItem], in allPhotos: [PhotoItem]) {
        guard photos.count == 1,
              let current = photos.first,
              let index = allPhotos.firstIndex(where: { $0.id == current.id }) else {
            prefetchQueue = []
            pendingPrefetchQueue = []
            lastPrefetchIndex = nil
            return
        }
        let isMovingBackward = lastPrefetchIndex.map { index < $0 } ?? false
        lastPrefetchIndex = index

        let step = isMovingBackward ? -1 : 1
        let ahead = (1...prefetchAhead).map { index + $0 * step }
        let behind = (1...prefetchBehind).map { index - $0 * step }
        pendingPrefetchQueue = (ahead + behind)
            .filter { allPhotos.indices.contains($0) }
            .map { allPhotos[$0] }
            .filter { !$0.isVideo }

        if isRapidNavigation {
            // Stop queuing work; the loading task starts the prefetch once the selection settles
            prefetchQueue = []
        } else {
            startPendingPrefetch()
        }
    }

    private func startPendingPrefetch() {
        prefetchQueue = pendingPrefetchQueue
        pendingPrefetchQueue = []
        guard !prefetchQueue.isEmpty else {
            return
        }
        RCLog("⏩ [Prefetch] \(prefetchQueue.map(\.url.lastPathComponent).joined(separator: ", "))")

        guard prefetchWorker == nil else {
            return
        }
        let cacheManager = previewsCacheManager
        prefetchWorker = Task(priority: .utility) { [weak self] in
            while let photo = self?.nextPhotoToPrefetch() {
                let result = await cacheManager.getImageWithInfo(for: photo, isPrefetch: true)
                RCLog("⏩ [Prefetch] \(photo.url.lastPathComponent): \(result.origin.rawValue), \(PhotoCacheManager.format(result.durationMs))\(result.joinedInFlight ? " (joined in-flight load)" : "")")
            }
            self?.prefetchWorker = nil
        }
    }

    private func nextPhotoToPrefetch() -> PhotoItem? {
        prefetchQueue.isEmpty ? nil : prefetchQueue.removeFirst()
    }

    private static func elapsedMs(since start: CFAbsoluteTime) -> String {
        PhotoCacheManager.format((CFAbsoluteTimeGetCurrent() - start) * 1000)
    }

    func toggleAlignment() {
        alignToTopLeft.toggle()
        appPrefs.set(alignToTopLeft, forKey: .alignToTopLeft)
    }

    func toggleExifExpanded() {
        exifIsExpanded.toggle()
        appPrefs.set(exifIsExpanded, forKey: .exifExpanded)
    }

    // MARK: - Zoom for multiple photos (synced pan, see MacFitGridView)

    func toggleMultiZoom() {
        guard (photos?.count ?? 0) > 1 else {
            return
        }
        if isMultiZoomed {
            exitMultiZoom()
        } else {
            isMultiZoomed = true
            loadMultiFullRes()
        }
    }

    func exitMultiZoom() {
        multiFullResTask?.cancel()
        multiFullResTask = nil
        isMultiZoomed = false
        isLoadingMultiFullRes = false
        multiFullRes = [:]
    }

    /// Loads the full resolution of the displayed photos one by one, dropping the ones no longer displayed.
    private func loadMultiFullRes() {
        multiFullResTask?.cancel()
        let photos = self.photos ?? []
        let wanted = Set(photos.map(\.path))
        multiFullRes = multiFullRes.filter { wanted.contains($0.key) }
        let missing = photos.filter { multiFullRes[$0.path] == nil }
        guard !missing.isEmpty else {
            isLoadingMultiFullRes = false
            return
        }
        isLoadingMultiFullRes = true
        multiFullResTask = Task {
            for photo in missing {
                let image = await fullResCacheManager.getImage(for: photo)
                guard !Task.isCancelled else {
                    return
                }
                if let image {
                    multiFullRes[photo.path] = image
                }
            }
            isLoadingMultiFullRes = false
        }
    }

    /// Turns HDR on/off for all photos until the app quits, and reloads what is on screen.
    func toggleHDR() {
        let enabled = !HDRSettings.shared.isEnabled
        HDRSettings.shared.isEnabled = enabled
        hdrEnabled = enabled
        imageReloadToken += 1

        // Drop full-res images decoded with the previous setting
        multiFullResTask?.cancel()
        multiFullRes = [:]
        isLoadingMultiFullRes = false
        let wasZoomed = fullResImage != nil || isLoadingFullRes
        exitZoom()

        guard let photos, !photos.isEmpty else {
            return
        }
        loadPhotos(photos)
        if wasZoomed && photos.count == 1 {
            loadFullResolution()
        }
    }

    func exitZoom() {
        fullResTask?.cancel()
        fullResTask = nil
        fullResImage = nil
        isLoadingFullRes = false
    }

    func loadFullResolution() {
        guard let photo = photos?.first else {
            return
        }
        guard fullResImage == nil && !isLoadingFullRes else {
            return
        }

        isLoadingFullRes = true

        fullResTask = Task {
            let image = await fullResCacheManager.getImage(for: photo)
            guard !Task.isCancelled else {
                return
            }
            self.fullResImage = image
            self.isLoadingFullRes = false
        }
    }

    /// Shows the PDF editor, closing the video editor if it is open.
    func openPDFEditor() {
        showVideoEditor = false
        showPDFEditor = true
    }

    /// Shows the video editor, closing the PDF editor if it is open.
    func openVideoEditor() {
        showPDFEditor = false
        showVideoEditor = true
    }

    var hasRawPhotos: Bool {
        photos?.contains(where: { $0.isRaw }) ?? false
    }

    func exportEmbeddedJPEGs() {
        #if os(macOS)
        guard exportJob == nil else {
            return
        }
        let paths = (photos ?? []).filter { $0.isRaw }.map { $0.url.path(percentEncoded: false) }
        guard let job = ExportJPEGJob.promptAndCreate(paths: paths, onFinished: { [weak self] in
            self?.exportJob = nil
        }) else {
            return
        }
        exportJob = job
        job.start()
        #endif
    }

    func reset() {
        hoveredPhoto = nil
        exitMultiZoom()
        photos = nil
        loadingTask?.cancel()
        loadingTask = nil
        prefetchQueue = []
        pendingPrefetchQueue = []
        lastPrefetchIndex = nil
        fullResTask?.cancel()
        fullResTask = nil
        images = nil
        fullResImage = nil
        isLoading = false
        isLoadingFullRes = false
    }
}
