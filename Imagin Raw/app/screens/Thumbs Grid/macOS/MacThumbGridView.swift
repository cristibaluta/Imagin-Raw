//
//  MacThumbGridView.swift
//  Imagin Raw
//
//  NSCollectionView-based photo grid — full feature parity with ThumbCell.
//
#if os(macOS)
import SwiftUI
import AppKit

struct MacThumbGridView: NSViewRepresentable {
    let delegate: ThumbCellDelegate
    let photos: [(title: String, photos: [PhotoItem])]
    let selectedPhotos: [PhotoItem]
    let itemSize: CGFloat
    let cellHeight: CGFloat
    let isDuplicateMode: Bool
    let onReview: ((Int) -> Void)?
    let onKeyPress: ((NSEvent) -> Bool)?
    let thumbsManager: PhotoCacheManager
    let isSearchActive: Bool

    @Binding var scrollToPhotoId: UUID?
    @Binding var scrollToCenteredPhotoId: UUID?
    @Binding var visibleSectionIndex: Int
    @Environment(\.colorScheme) private var colorScheme: ColorScheme

    func makeCoordinator() -> MacThumbGridCoordinator {
        MacThumbGridCoordinator(itemSize: itemSize, cellHeight: cellHeight, delegate: delegate)
    }

    func makeNSView(context: Context) -> NSScrollView {
        print(">>>>>>> make NSView photos.count \(photos.count)")
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        context.coordinator.scrollView = scrollView
        buildCollectionView(in: scrollView, context: context)
        context.coordinator.observeScrollView(scrollView)

        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        print(">>>>>>> update NSView photos.count \(photos.count)")
        let coord = context.coordinator
        coord.colorScheme = colorScheme
        coord.onVisibleSectionChanged = { idx in
            DispatchQueue.main.async {
                self.visibleSectionIndex = idx
            }
        }

        let photosChanged     = photoIDs(from: coord.photos) != photoIDs(from: photos)
        let sizeChanged       = coord.itemSize != itemSize || coord.cellHeight != cellHeight
        let selectedPhotosChanged = coord.selectedPhotos != selectedPhotos
        // Same photos in the same order, but some metadata changed (rating, label, state...)
        let photosContentChanged = !photosChanged
            && coord.photos.flatMap(\.photos) != photos.flatMap(\.photos)

        let oldPhotos = coord.photos
        let oldSelectedIDs = Set(coord.selectedPhotos.map(\.id))

        coord.delegate = delegate
        coord.photos = photos
        coord.selectedPhotos = selectedPhotos
        coord.itemSize = itemSize
        coord.cellHeight = cellHeight
        coord.isDuplicateMode = isDuplicateMode
        coord.onReview = onReview
        coord.onKeyDown = { event in
            self.onKeyPress?(event) ?? false
        }

        guard let collectionView = coord.collectionView else {
            return
        }
        if sizeChanged {
            buildCollectionView(in: scrollView, context: context)
            keepSelectionCentered(in: coord)
        }
        if photosChanged {
            if !sizeChanged, let removal = removals(from: oldPhotos, to: photos) {
                // Only photos were removed: delete those cells instead of reloading everything.
                // The data source (coord.photos) is already updated.
                // A photo auto-selected after a delete can end up outside the visible area.
                let newlySelected = selectedPhotos.first { !oldSelectedIDs.contains($0.id) }
                let target = newlySelected.flatMap { indexPath(of: $0.id) }
                collectionView.animator().performBatchUpdates({
                    if !removal.sections.isEmpty {
                        collectionView.deleteSections(removal.sections)
                    }
                    if !removal.items.isEmpty {
                        collectionView.deleteItems(at: removal.items)
                    }
                }, completionHandler: { [weak collectionView] _ in
                    MainActor.assumeIsolated {
                        guard let target, let collectionView,
                              target.section < collectionView.numberOfSections,
                              target.item < collectionView.numberOfItems(inSection: target.section),
                              let frame = collectionView.layoutAttributesForItem(at: target)?.frame else {
                            return
                        }
                        collectionView.scrollToVisible(frame)
                    }
                })
            } else {
                collectionView.reloadData()
            }
        }
        if selectedPhotosChanged || photosContentChanged {
            // Only touch the cells that changed: reconfiguring every visible cell (context menu,
            // layout...) on each selection change made keyboard navigation slow on the main thread.
            let newSelectedIDs = Set(selectedPhotos.map(\.id))
            let latestById: [UUID: PhotoItem]? = photosContentChanged
                ? Dictionary(photos.flatMap(\.photos).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                : nil

            for item in collectionView.visibleItems() {
                guard let cell = item as? MacThumbCell, let current = cell.currentPhoto else {
                    continue
                }
                let isSelected = newSelectedIDs.contains(current.id)
                if let latest = latestById?[current.id], latest != current {
                    cell.configure(with: latest,
                                   colorScheme: colorScheme,
                                   isSelected: isSelected,
                                   itemSize: itemSize,
                                   delegate: delegate)
                } else if isSelected != oldSelectedIDs.contains(current.id) {
                    cell.updateSelection(isSelected: isSelected)
                }
            }
        }

//        if photosChanged || sizeChanged || dupChanged || dateGroupsChanged || sortChanged {
//            let headerHeight: CGFloat = (duplicateResult != nil || isDateGrouped) ? 32 : 0
//            collectionView.collectionViewLayout = coord.makeLayout(itemSize: itemSize,
//                                                                   cellHeight: cellHeight,
//                                                                   headerHeight: headerHeight)
//            collectionView.reloadData()
//        }

        if let scrollToPhotoId {
            var targetIndexPath: IndexPath?

            outer: for (s, group) in photos.enumerated() {
                for (i, photo) in group.photos.enumerated() {
                    if photo.id == scrollToPhotoId {
                        targetIndexPath = IndexPath(item: i, section: s)
                        break outer
                    }
                }
            }

            if let targetIndexPath {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.allowsImplicitAnimation = true
                    if let headerAttrs = collectionView.collectionViewLayout?.layoutAttributesForSupplementaryView(
                           ofKind: NSCollectionView.elementKindSectionHeader,
                           at: IndexPath(item: 0, section: targetIndexPath.section)),
                       let scrollView = collectionView.enclosingScrollView {
                        scrollView.contentView.animator().setBoundsOrigin(NSPoint(x: 0, y: headerAttrs.frame.minY))
                    } else {
                        collectionView.animator().scrollToItems(at: [targetIndexPath], scrollPosition: .centeredVertically)
                    }
                }
            }

            DispatchQueue.main.async {
                self.scrollToPhotoId = nil
            }
        }

        if let photoId = scrollToCenteredPhotoId {
            var targetIndexPath: IndexPath?

            outer: for (s, group) in photos.enumerated() {
                for (i, photo) in group.photos.enumerated() {
                    if photo.id == photoId {
                        targetIndexPath = IndexPath(item: i, section: s)
                        break outer
                    }
                }
            }

            if let targetIndexPath {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.allowsImplicitAnimation = true
                    collectionView.animator().scrollToItems(at: [targetIndexPath], scrollPosition: .centeredVertically)
                }
            }

            DispatchQueue.main.async {
                self.scrollToCenteredPhotoId = nil
            }
        }
    }

    private func indexPath(of photoId: PhotoItem.ID) -> IndexPath? {
        for (s, group) in photos.enumerated() {
            if let i = group.photos.firstIndex(where: { $0.id == photoId }) {
                return IndexPath(item: i, section: s)
            }
        }
        return nil
    }

    /// A new collection view starts at the top. After the grid type changes, bring the first selected
    /// photo back into the middle of the screen.
    private func keepSelectionCentered(in coord: MacThumbGridCoordinator) {
        let selectedIds = Set(selectedPhotos.map(\.id))
        var target: IndexPath?
        outer: for (s, group) in photos.enumerated() {
            for (i, photo) in group.photos.enumerated() where selectedIds.contains(photo.id) {
                target = IndexPath(item: i, section: s)
                break outer
            }
        }
        guard let target else {
            return
        }
        // The new layout is only valid after the view has been laid out
        DispatchQueue.main.async { [weak collectionView = coord.collectionView] in
            guard let collectionView else {
                return
            }
            collectionView.layoutSubtreeIfNeeded()
            collectionView.scrollToItems(at: [target], scrollPosition: .centeredVertically)
        }
    }

    private func buildCollectionView(in scrollView: NSScrollView, context: Context) {
        let coord = context.coordinator
        let headerHeight: CGFloat = 32

        let cv = MacKeyableCollectionView()
        cv.onKeyDown = { event in
            coord.onKeyDown?(event) ?? false
        }
        cv.collectionViewLayout = coord.makeLayout(itemSize: itemSize,
                                               cellHeight: cellHeight,
                                               headerHeight: headerHeight)
        cv.dataSource = coord
        cv.delegate = coord
        cv.prefetchDataSource = coord
        cv.registerForDraggedTypes([.URL])
        cv.setDraggingSourceOperationMask(.every, forLocal: false)
        cv.isSelectable = true
        cv.allowsMultipleSelection = true
        cv.backgroundColors = [NSColor.clear]

        cv.register(MacThumbCell.self, forItemWithIdentifier: MacThumbCell.identifier)
        cv.register(MacDuplicateSectionHeader.self,
                    forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
                    withIdentifier: MacDuplicateSectionHeader.identifier)
        cv.register(MacDateSectionHeader.self,
                    forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
                    withIdentifier: MacDateSectionHeader.identifier)

        coord.collectionView = cv

        scrollView.documentView = cv

        if !isSearchActive {
            DispatchQueue.main.async {
                cv.window?.makeFirstResponder(cv)
            }
        }
    }

    /// Returns the index paths (in the old data) to delete if `new` is `old` with only some photos removed,
    /// keeping order and section titles. Returns nil for any other kind of change.
    private func removals(from old: [(title: String, photos: [PhotoItem])],
                          to new: [(title: String, photos: [PhotoItem])]) -> (items: Set<IndexPath>, sections: IndexSet)? {
        var items = Set<IndexPath>()
        var sections = IndexSet()
        var j = 0

        for (s, oldGroup) in old.enumerated() {
            if j < new.count, new[j].title == oldGroup.title {
                // Same section: the new photos must be a subsequence of the old ones
                let newGroup = new[j]
                var k = 0
                for (i, photo) in oldGroup.photos.enumerated() {
                    if k < newGroup.photos.count, newGroup.photos[k].id == photo.id {
                        k += 1
                    } else {
                        items.insert(IndexPath(item: i, section: s))
                    }
                }
                guard k == newGroup.photos.count else {
                    return nil
                }
                j += 1
            } else {
                sections.insert(s)
            }
        }
        guard j == new.count, !items.isEmpty || !sections.isEmpty else {
            return nil
        }
        return (items, sections)
    }

    private func photoIDs(from groups: [(title: String, photos: [PhotoItem])]) -> [PhotoItem.ID] {
        groups.flatMap(\.photos).map(\.id)
    }
}
#endif
