//
//  MacThumbCell+ContextMenu.swift
//  Imagin Raw
//
//  Created by Cristian Baluta on 05/06/2026.
//

#if os(macOS)
import AppKit

extension MacThumbCell {

    func makeContextMenu(for photo: PhotoItem) -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        return menu
    }

    func populateMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let photo = currentPhoto else {
            return
        }

        // Review — resolves selected photos at action time
        let selectedCount = delegate?.selectedPhotosCount() ?? 0
        let reviewCount = max(selectedCount, 1)
        let review = NSMenuItem(title: "Review Photos\(reviewCount >= 2 ? " (\(reviewCount))" : "")",
                                action: reviewCount >= 2 ? #selector(handleReview) : nil,
                                keyEquivalent: " ")
        review.keyEquivalentModifierMask = []
        review.image = NSImage(systemSymbolName: "eye", accessibilityDescription: nil)
        menu.addItem(review)

        // Create video
        let createVideo = NSMenuItem(title: "Create Video...",
                                     action: reviewCount >= 2 ? #selector(handleCreateVideo) : nil,
                                     keyEquivalent: "")
        createVideo.image = NSImage(systemSymbolName: "movieclapper", accessibilityDescription: nil)
        createVideo.isEnabled = reviewCount > 1
        menu.addItem(createVideo)

        // Create PDF
        let createPDF = NSMenuItem(title: "Create PDF...",
                                   action: reviewCount >= 2 ? #selector(handleCreatePDF) : nil,
                                   keyEquivalent: "")
        createPDF.image = NSImage(systemSymbolName: "doc.richtext", accessibilityDescription: nil)
        createPDF.isEnabled = reviewCount > 1
        menu.addItem(createPDF)

        // Export embedded JPEG
        let isRaw = photo.isRaw
        let extract = NSMenuItem(title: "Export Embedded JPEG...",
                                 action: isRaw ? #selector(handleExtractPreviews) : nil,
                                 keyEquivalent: "")
        extract.image = NSImage(systemSymbolName: "photo.badge.arrow.down", accessibilityDescription: nil)
        extract.isEnabled = isRaw
        menu.addItem(extract)

        menu.addItem(.separator())

        let url = URL(fileURLWithPath: photo.path)
        let supportsMetadata = isRaw || JpegMetadataWriter.isSupported(url)

        // Rate submenu
        let rateItem = NSMenuItem(title: "Rate", action: nil, keyEquivalent: "")
        if !supportsMetadata {
            rateItem.isEnabled = false
        }
        let rateMenu = NSMenu()
        for i in 0...5 {
            let title = i == 0 ? "No Rating" : String(repeating: "★", count: i)
            let item = NSMenuItem(title: title, action: #selector(handleSetRating(_:)), keyEquivalent: i > 0 ? "\(i)" : "-")
            item.keyEquivalentModifierMask = []
            item.tag = i
            if photo.effectiveRating == i {
                item.state = .on
            }
            rateMenu.addItem(item)
        }
        rateItem.submenu = rateMenu
        menu.addItem(rateItem)

        // Label submenu
        let labelItem = NSMenuItem(title: "Label", action: nil, keyEquivalent: "")
        if !supportsMetadata {
            labelItem.isEnabled = false
        }
        let labelMenu = NSMenu()
        let labels: [(name: PhotoLabel, key: String)] = [
            (PhotoLabel.select, "6"),
            (PhotoLabel.second, "7"),
            (PhotoLabel.approved, "8"),
            (PhotoLabel.review, "9"),
            (PhotoLabel.todo, "0")
        ]
        let xmpLabel = PhotoLabel(rawValue: photo.xmp?.label ?? "") ?? .noLabel
        for (label, key) in labels {
            let item = NSMenuItem(title: label.rawValue, action: #selector(handleSetLabel(_:)), keyEquivalent: key)
            item.keyEquivalentModifierMask = []
            item.representedObject = label
            if xmpLabel == label {
                item.state = .on
            }
            let colorDot = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
                label.nsColor.setFill()
                NSBezierPath(ovalIn: rect).fill()
                return true
            }
            item.image = colorDot
            labelMenu.addItem(item)
        }
        let removeItem = NSMenuItem(title: PhotoLabel.noLabel.rawValue, action: #selector(handleRemoveLabel), keyEquivalent: "-")
        removeItem.keyEquivalentModifierMask = []
        if xmpLabel == .noLabel {
            removeItem.state = .on
        }
        labelMenu.addItem(.separator())
        labelMenu.addItem(removeItem)
        labelItem.submenu = labelMenu
        menu.addItem(labelItem)

        // Approve
        let approveItem = NSMenuItem(title: "Approve", action: supportsMetadata ? #selector(handleApprove) : nil, keyEquivalent: "a")
        approveItem.keyEquivalentModifierMask = []
        approveItem.image = NSImage(systemSymbolName: "hand.thumbsup.fill", accessibilityDescription: nil)
        if !supportsMetadata {
            approveItem.isEnabled = false
        }
        menu.addItem(approveItem)

        // Reject
        let rejectItem = NSMenuItem(title: "Reject", action: supportsMetadata ? #selector(handleReject) : nil, keyEquivalent: "x")
        rejectItem.keyEquivalentModifierMask = []
        rejectItem.image = NSImage(systemSymbolName: "hand.thumbsdown.fill", accessibilityDescription: nil)
        if !supportsMetadata { rejectItem.isEnabled = false }
        menu.addItem(rejectItem)

        menu.addItem(.separator())
        let finder = NSMenuItem(title: "Show in Finder", action: #selector(handleShowInFinder), keyEquivalent: "")
        menu.addItem(finder)

        // Open with submenu
        if let apps = delegate?.discoveredPhotoApps(), !apps.isEmpty {
            let openWithItem = NSMenuItem(title: "Open with", action: nil, keyEquivalent: "")
            let openWithMenu = NSMenu()
            for app in apps {
                let appItem = NSMenuItem(title: app.name, action: #selector(handleOpenWithApp(_:)), keyEquivalent: "")
                appItem.representedObject = app
                appItem.image = NSWorkspace.shared.icon(forFile: app.url.path)
                appItem.image?.size = NSSize(width: 16, height: 16)
                openWithMenu.addItem(appItem)
            }
            openWithItem.submenu = openWithMenu
            menu.addItem(openWithItem)
        }

        menu.addItem(.separator())

        let quickCopy = NSMenuItem(title: PhotoCopySheetModel.quickCopyTitle(), action: #selector(handleQuickCopy), keyEquivalent: "c")
        quickCopy.keyEquivalentModifierMask = [.option]
        menu.addItem(quickCopy)
        let copy = NSMenuItem(title: "Copy to...", action: #selector(handleCopyTo), keyEquivalent: "")
        menu.addItem(copy)
        let rename = NSMenuItem(title: "Rename...", action: #selector(handleRenameTo), keyEquivalent: "")
        menu.addItem(rename)

        menu.addItem(.separator())

        let trash = NSMenuItem(title: "Move to Trash",
                               action: #selector(handleMoveToTrash),
                               keyEquivalent: String(Unicode.Scalar(NSBackspaceCharacter)!))
        trash.keyEquivalentModifierMask = [.command]
        trash.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        menu.addItem(trash)

        if photo.state == .rejected, let count = delegate?.markedForDeletionCount(), count > 0 {
            let all = NSMenuItem(title: "Move to Trash all Rejected Photos (\(count))",
                                 action: #selector(handleMoveAllToTrash),
                                 keyEquivalent: "")
            all.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
            menu.addItem(all)
        }
    }

    @objc private func handleReview() {
        guard let currentPhoto else {
            return
        }
        delegate?.onReviewSelected(photo: currentPhoto)
    }

    @objc private func handleCreateVideo() {
        guard let currentPhoto else {
            return
        }
        delegate?.onCreateVideo(photos: [currentPhoto])
    }

    @objc private func handleCreatePDF() {
        guard let currentPhoto else {
            return
        }
        delegate?.onCreatePDF(photos: [currentPhoto])
    }

    @objc private func handleShowInFinder() {
        // Paths with empty spaces inside should not be encoded
        guard let path = currentPhoto?.url.path(percentEncoded: false) else {
            return
        }
        NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "")
    }

    @objc private func handleOpenWithApp(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? PhotoApp,
              let photo = currentPhoto else {
            return
        }
        delegate?.onOpenWith(photo: photo, app: app)
    }

    @objc private func handleCopyTo() {
        guard let p = currentPhoto else {
            return
        }
        delegate?.onCopyTo(photo: p)
    }

    @objc private func handleQuickCopy() {
        guard let p = currentPhoto else {
            return
        }
        delegate?.onQuickCopy(photo: p)
    }

    @objc private func handleRenameTo() {
        guard let p = currentPhoto else {
            return
        }
        delegate?.onRenameTo(photo: p)
    }

    @objc private func handleExtractPreviews() {
        guard let p = currentPhoto else {
            return
        }
        delegate?.onExtractPreviews(photo: p)
    }

    @objc private func handleMoveToTrash() {
        guard let p = currentPhoto else {
            return
        }
        delegate?.onMoveToTrash(photo: p)
    }

    @objc private func handleMoveAllToTrash() {
        guard let p = currentPhoto else {
            return
        }
        delegate?.onMoveAllMarkedToTrash(photo: p)
    }

    @objc private func handleSetRating(_ sender: NSMenuItem) {
        guard let p = currentPhoto else {
            return
        }
        delegate?.onRatingChanged(photo: p, rating: sender.tag)
    }

    @objc private func handleSetLabel(_ sender: NSMenuItem) {
        guard let p = currentPhoto, let label = sender.representedObject as? PhotoLabel else {
            return
        }
        delegate?.onLabelChanged(photo: p, label: label)
    }

    @objc private func handleRemoveLabel() {
        guard let p = currentPhoto else {
            return
        }
        delegate?.onLabelChanged(photo: p, label: nil)
    }

    @objc private func handleApprove() {
        guard let p = currentPhoto else {
            return
        }
        delegate?.onApprove(photo: p)
    }

    @objc private func handleReject() {
        guard let p = currentPhoto else {
            return
        }
        delegate?.onReject(photo: p)
    }
}
#endif
