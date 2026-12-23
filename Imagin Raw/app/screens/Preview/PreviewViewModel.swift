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
    /// Loop draining `prefetchQueue`, one photo at a time, in parallel with the displayed photo
    private var prefetchWorker: Task<Void, Never>?
    /// Index of the previously displayed photo, used to detect the navigation direction
    private var lastPrefetchIndex: Int?

    /// How many previews to prepare in the navigation direction, and in the opposite one
    private let prefetchAhead = 3
    private let prefetchBehind = 1

    init(previewsCacheManager: PhotoCacheManager, fullResCacheManager: PhotoCacheManager) {
        self.previewsCacheManager = previewsCacheManager
        self.fullResCacheManager = fullResCacheManager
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
        loadingTask = Task(priority: .userInitiated) { [photos] in
            guard !Task.isCancelled else {
                return
            }
            let images: [IRImage]?
            var result: ImageLoadResult?
            if let photo = photos.first {
                result = await previewsCacheManager.getImageWithInfo(for: photo)
                images = result?.image.map { [$0] }
            }
            else {
                images = nil
            }

            guard !Task.isCancelled else {
                if let photo = photos.first {
                    RCLog("🖼️ [Preview] \(photo.url.lastPathComponent): cancelled after \(Self.elapsedMs(since: selectionTime)) (selection changed)")
                }
                return
            }
            self.images = images
            isLoading = false

            if let photo = photos.first, let result {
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
        }
    }

    /// Prepares the previews of the photos around the displayed one, so navigating to them
    /// shows them from memory. Prioritizes the navigation direction. Runs in parallel with the
    /// displayed photo and is retargeted (not restarted) when the selection changes, so it keeps
    /// up even when the user navigates faster than a photo can be decoded.
    func prefetchNeighbours(of photos: [PhotoItem], in allPhotos: [PhotoItem]) {
        guard photos.count == 1,
              let current = photos.first,
              let index = allPhotos.firstIndex(where: { $0.id == current.id }) else {
            prefetchQueue = []
            lastPrefetchIndex = nil
            return
        }
        let isMovingBackward = lastPrefetchIndex.map { index < $0 } ?? false
        lastPrefetchIndex = index

        let step = isMovingBackward ? -1 : 1
        let ahead = (1...prefetchAhead).map { index + $0 * step }
        let behind = (1...prefetchBehind).map { index - $0 * step }
        prefetchQueue = (ahead + behind)
            .filter { allPhotos.indices.contains($0) }
            .map { allPhotos[$0] }
            .filter { !$0.isVideo }

        RCLog("⏩ [Prefetch] \(isMovingBackward ? "backward" : "forward") from #\(index): \(prefetchQueue.map(\.url.lastPathComponent).joined(separator: ", "))")

        guard prefetchWorker == nil, !prefetchQueue.isEmpty else {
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
        lastPrefetchIndex = nil
        fullResTask?.cancel()
        fullResTask = nil
        images = nil
        fullResImage = nil
        isLoading = false
        isLoadingFullRes = false
    }
}
