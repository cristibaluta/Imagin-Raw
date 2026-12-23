//
//  AppState.swift
//  Imagin Raw
//
//  Created by Cristian Baluta on 18.06.2026.
//

import Foundation
import Combine
import SwiftUI

@MainActor
class AppState: ObservableObject {

    // Used to display info in the nav bar
    @Published var selectedFolder: FolderItem?
    @Published var includeSubfolders: Bool = false
    @Published var selectedPhotos: [PhotoItem]?
    @Published var reviewGroup: ReviewGroupItem?// Photos to be displayed in the review screen
    @Published var externalAppManager: ExternalAppManager

    #if os(iOS)
    @Published var feedPhotos: [PhotoItem] = []
    #endif

    let thumbnailsCacheManager = PhotoCacheManager(thumbSize: .s256)
    let previewsCacheManager = PhotoCacheManager(thumbSize: ThumbSize.selectedPreview)
    let fullResCacheManager = PhotoCacheManager(thumbSize: .full)

    let fileSystemModel: FileSystemModel
    let thumbsGridViewModel: ThumbGridViewModel
    let previewViewModel: PreviewViewModel
    let reviewViewModel: ReviewViewModel
    let trashService: PhotoTrashService
    let duplicatesFinderModel: DuplicatesFinderViewModel

    let gameControllerStore = GameControllerStore()

    private var cancellables = Set<AnyCancellable>()
    /// The left trigger acts as Shift while held
    private var isControllerShiftHeld = false

    init() {
        fileSystemModel = FileSystemModel()
        let trashService = PhotoTrashService(fileSystemModel: fileSystemModel,
                                             cacheManagers: [thumbnailsCacheManager, previewsCacheManager, fullResCacheManager])
        self.trashService = trashService

        let duplicatesFinderModel = DuplicatesFinderViewModel(thumbsManager: thumbnailsCacheManager)
        self.duplicatesFinderModel = duplicatesFinderModel

        let externalAppManager = ExternalAppManager()
        self.externalAppManager = externalAppManager

        thumbsGridViewModel = ThumbGridViewModel(fileSystemModel: fileSystemModel,
                                                 thumbsManager: thumbnailsCacheManager,
                                                 trashService: trashService,
                                                 duplicatesFinderModel: duplicatesFinderModel,
                                                 externalAppManager: externalAppManager)
        previewViewModel = PreviewViewModel(previewsCacheManager: previewsCacheManager,
                                            fullResCacheManager: fullResCacheManager,
                                            thumbnailsCacheManager: thumbnailsCacheManager)
        reviewViewModel = ReviewViewModel(previewsCacheManager: previewsCacheManager,
                                          fullResCacheManager: fullResCacheManager)

        // Monitor clicks
        // 1a. When album changes in the sidebar, load the thumbnails of that album
        fileSystemModel.$selectedFolder
            .sink { [weak self] folder in
                guard let self, let folder else {
                    return
                }
                Task {
                    self.previewViewModel.reset()
                    self.selectedFolder = folder
                    self.thumbsGridViewModel.loadPhotosForFolder(folder, includeSubfolders: self.includeSubfolders)
                    // Reset the subfolder state for the next single clicks
                    self.includeSubfolders = false
                }
            }
            .store(in: &cancellables)

        // 1b. When root folders are added or removed from the sidebar
        fileSystemModel.$rootFolders
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        // 2a. Batch file update: add/remove/reload only the changed photos
        fileSystemModel.photoFileDidChangeSubject
            .sink { [weak self] urls in
                guard let self else {
                    return
                }
                // External deletes — evict from all cache tiers
                let allPhotos = self.thumbsGridViewModel.photosModel?.photos ?? []
                for url in urls where !FileManager.default.fileExists(atPath: url.path) {
                    if let photo = allPhotos.first(where: { $0.url == url }) {
                        self.trashService.cacheManagers.forEach { $0.deleteThumbnail(for: photo) }
                    }
                }
                self.thumbsGridViewModel.applyFileSystemChanges(at: urls)
            }
            .store(in: &cancellables)

        // 2b. Broad reload fallback for directory-level changes (new subfolder, rename, etc.)
        fileSystemModel.folderContentDidChangeSubject
            .sink { [weak self] _ in
                self?.thumbsGridViewModel.reloadPhotos()
            }
            .store(in: &cancellables)

        // 3. When a thumbnail is selected, display it in the preview
        thumbsGridViewModel.$selectedPhotos
            .sink { [weak self] photos in
                Task { [weak self] in
                    guard let self else {
                        return
                    }
                    let isSameSelection = self.selectedPhotos?.map(\.id) == photos.map(\.id)
                    self.selectedPhotos = photos
                    self.updateControllerLight(selected: photos, in: self.thumbsGridViewModel.filteredAndSortedPhotos)
                    // Only metadata changed (rating, label...): don't reload the preview
                    if isSameSelection {
                        return
                    }
                    self.previewViewModel.loadPhotos(photos)
                    self.previewViewModel.prefetchNeighbours(of: photos, in: self.thumbsGridViewModel.filteredAndSortedPhotos)
                    self.previewViewModel.pageInfo = self.thumbsGridViewModel.currentPageInfo
                    // Paging while reviewing: show the new page in the review
                    if let rg = self.reviewGroup, rg.isPageReview, !photos.isEmpty,
                       rg.group.photos.map(\.id) != photos.map(\.id) {
                        self.thumbsGridViewModel.buildReviewGroupItemFromPhotos(photos)
                    }
                }
            }
            .store(in: &cancellables)

        previewViewModel.onPageChange = { [weak self] offset in
            self?.thumbsGridViewModel.goToPage(offset: offset)
        }

        previewViewModel.onReview = { [weak self] photos in
            self?.thumbsGridViewModel.buildReviewGroupItemFromPhotos(photos)
        }

        // Hover overlay actions in the preview apply to the hovered photo only
        previewViewModel.onRatingChanged = { [weak self] photo, rating in
            self?.thumbsGridViewModel.applyRating(rating, to: [photo])
        }
        previewViewModel.onApprove = { [weak self] photo in
            self?.thumbsGridViewModel.applyLabel(.approved, to: [photo])
        }
        previewViewModel.onReject = { [weak self] photo in
            self?.thumbsGridViewModel.toggleRejectedState(for: [photo])
        }
        previewViewModel.onRemove = { [weak self] photo in
            self?.thumbsGridViewModel.deselectPhoto(photo)
        }
        thumbsGridViewModel.hoveredPhotoProvider = { [weak self] in
            guard let self else {
                return nil
            }
            // While reviewing, the actions target the active photo of the review
            if self.reviewGroup != nil {
                return self.reviewViewModel.activeTarget
            }
            return self.previewViewModel.hoveredPhoto
        }
        thumbsGridViewModel.$filteredAndSortedPhotos
            .sink { [weak self] photos in
                self?.previewViewModel.refreshMetadata(from: photos)
                self?.reviewViewModel.refreshMetadata(from: photos)
                if let self {
                    self.updateControllerLight(selected: self.thumbsGridViewModel.selectedPhotos, in: photos)
                }
            }
            .store(in: &cancellables)

        reviewViewModel.onRemove = { [weak self] photo in
            self?.thumbsGridViewModel.deselectPhoto(photo)
        }

        // Keep the controller light in sync with the active photo of the review (focus, hover, metadata)
        // and restore the selection's light when the review closes. The hop to the next run loop
        // is needed because these publishers fire before the value changes.
        reviewViewModel.objectWillChange
            .merge(with: $reviewGroup.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else {
                    return
                }
                self.updateControllerLight(selected: self.thumbsGridViewModel.selectedPhotos,
                                           in: self.thumbsGridViewModel.filteredAndSortedPhotos)
            }
            .store(in: &cancellables)

        reviewViewModel.onPageChange = { [weak self] offset in
            self?.thumbsGridViewModel.goToPage(offset: offset)
        }

        thumbsGridViewModel.onReviewSelected = { [weak self] reviewGroupItem in
            self?.reviewGroup = reviewGroupItem
            if let group = reviewGroupItem {
                self?.reviewViewModel.setup(with: group)
                self?.reviewViewModel.pageInfo = group.isPageReview ? self?.thumbsGridViewModel.currentPageInfo : nil
            }
        }

        listenToGameController()
    }

    private func listenToGameController() {
        let stream = gameControllerStore.buttonPresses
        Task { [weak self] in
            for await press in stream {
                if press.button == .leftTrigger {
                    self?.isControllerShiftHeld = press.isPressed
                } else if press.isPressed {
                    self?.handleGameControllerButton(press.button)
                }
            }
        }
    }

    /// Leaves fullscreen (if active) and closes the review
    func exitFullScreenReview() {
        #if os(macOS)
        if let window = NSApp.keyWindow ?? NSApp.mainWindow,
           window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        }
        #endif
        reviewGroup = nil
    }

    private func handleGameControllerButton(_ button: GameControllerStore.ButtonPress.Button) {
        switch button {
            case .leftShoulder:
                // Same as the F key: toggle the fullscreen review
                if reviewGroup != nil {
                    exitFullScreenReview()
                    return
                }
                let photos = thumbsGridViewModel.selectedPhotos
                guard !photos.isEmpty else {
                    return
                }
                if reviewGroup == nil {
                    thumbsGridViewModel.buildReviewGroupItemFromPhotos(photos)
                }
                #if os(macOS)
                if let window = NSApp.keyWindow ?? NSApp.mainWindow,
                   !window.styleMask.contains(.fullScreen) {
                    window.toggleFullScreen(nil)
                }
                #endif
            case .leftTrigger:
                break
            case .dpadLeft, .dpadRight:
                if reviewGroup != nil {
                    // Photo by photo, or page by page while the trigger (shift) is held
                    let left = button == .dpadLeft
                    if isControllerShiftHeld {
                        left ? reviewViewModel.navigateLeft() : reviewViewModel.navigateRight()
                    } else {
                        left ? reviewViewModel.stepLeft() : reviewViewModel.stepRight()
                    }
                } else {
                    thumbsGridViewModel.handleGameControllerButton(button)
                }
            case .rightShoulder:
                // Space: toggle the review
                if reviewGroup != nil {
                    reviewGroup = nil
                    return
                }
                let photos = thumbsGridViewModel.selectedPhotos
                if !photos.isEmpty {
                    thumbsGridViewModel.buildReviewGroupItemFromPhotos(photos)
                }
            case .touchpad:
                // Click on the touchpad: toggle the 100% zoom, like the Z key
                if reviewGroup != nil {
                    reviewViewModel.toggleZoom()
                } else {
                    NotificationCenter.default.post(name: .toggleZoom, object: nil)
                }
            case .y where reviewGroup != nil:
                reviewViewModel.approveTargets()
            case .a where reviewGroup != nil:
                reviewViewModel.toggleDeleteTargets()
            case .x where reviewGroup != nil:
                let targets = reviewViewModel.targetPhotos
                if !targets.isEmpty {
                    thumbsGridViewModel.quickCopy(photos: targets)
                }
            default:
                thumbsGridViewModel.handleGameControllerButton(button)
        }
    }

    private func updateControllerLight(selected: [PhotoItem], in all: [PhotoItem]) {
        var photo = selected.first.flatMap { s in all.first(where: { $0.id == s.id }) ?? s }
        // While reviewing, the light shows the active photo of the review
        if reviewGroup != nil, let active = reviewViewModel.activeTarget ?? reviewViewModel.photos.first {
            photo = active
        }
        let label: PhotoLabel
        if photo?.state == .rejected {
            label = .rejected
        } else {
            label = PhotoLabel(rawValue: photo?.xmp?.label ?? "") ?? .noLabel
        }
        gameControllerStore.setLabelColor(label)
    }

    /// Pending URL to open — set before the window is ready, consumed in handleOpenUrl.
    static var pendingOpenURL: URL? = nil

    func handleOpenUrl(_ url: URL) {
        var isDir: ObjCBool = false
        let isDirectory = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
        let folderURL = isDirectory ? url : url.deletingLastPathComponent()
        let fileURL = isDirectory ? nil : url

        RCLog("received: \(url.lastPathComponent) | isDirectory: \(isDirectory) | folderURL: \(folderURL.path)")

        guard let folder = fileSystemModel.findOrBuildFolder(for: folderURL) else {
            return
        }

        if let fileURL {
            thumbsGridViewModel.pendingSelectURL = fileURL
        }
        RCLog("setting selectedFolder: \(folder.url.path)")
        fileSystemModel.selectedFolder = folder
    }

}
