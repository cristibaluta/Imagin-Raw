import AppKit
import Observation
import SwiftUI

/// Zoom of the preview. 100 % is one photo pixel per screen pixel.
@MainActor
@Observable
final class ZoomState {
    fileprivate(set) var percent = 100
    fileprivate(set) var isFit = true
    /// Screen pixels the photo's long edge currently covers.
    fileprivate(set) var displayedLongEdge: CGFloat = 0
    @ObservationIgnored fileprivate weak var view: ZoomScrollView?

    func fit() { view?.fit(animated: true) }
    func actualSize() { view?.setZoom(1, at: nil) }
}

/// The preview in an `NSScrollView`, which provides trackpad pinch, scrolling and momentum.
/// Double-click switches between fit and 100 %, dragging pans.
struct ZoomableImage: NSViewRepresentable {
    let image: CGImage?
    /// The photo's size in pixels at full resolution; `image` may be smaller.
    let fullSize: CGSize
    let photo: URL?
    let zoom: ZoomState

    func makeNSView(context: Context) -> ZoomScrollView {
        let view = ZoomScrollView(zoom: zoom)
        zoom.view = view
        return view
    }

    func updateNSView(_ view: ZoomScrollView, context: Context) {
        view.show(image, fullSize: fullSize, photo: photo)
    }
}

final class ZoomScrollView: NSScrollView {
    private let state: ZoomState
    private let canvas = ImageCanvas()
    private var fullSize = CGSize.zero
    private var photo: URL?
    /// Keeps the photo fitted while the window is resized, until the user zooms.
    private var isFit = true
    private static let margin: CGFloat = 12
    private static let maximumZoom: CGFloat = 8

    init(zoom: ZoomState) {
        self.state = zoom
        super.init(frame: .zero)
        contentView = CenteringClipView()
        drawsBackground = false
        hasHorizontalScroller = true
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        allowsMagnification = true
        documentView = canvas

        contentView.postsBoundsChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(boundsChanged),
                           name: NSView.boundsDidChangeNotification, object: contentView)
        center.addObserver(self, selector: #selector(pinchEnded),
                           name: NSScrollView.didEndLiveMagnifyNotification, object: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var backingScale: CGFloat {
        window?.backingScaleFactor ?? 2
    }

    private var fitZoom: CGFloat {
        let size = canvas.frame.size
        guard size.width > 0, size.height > 0 else { return 1 }
        let width = max(frame.width - 2 * Self.margin, 1), height = max(frame.height - 2 * Self.margin, 1)
        return min(width / size.width, height / size.height)
    }

    func show(_ image: CGImage?, fullSize: CGSize, photo: URL?) {
        canvas.image = image
        let isNewPhoto = photo != self.photo
        self.photo = photo
        if isNewPhoto { isFit = true }
        // A sharper or softer render of the same photo keeps the canvas size, and so the position.
        guard isNewPhoto || fullSize != self.fullSize else { return }
        self.fullSize = fullSize
        resizeCanvas()
    }

    private func resizeCanvas() {
        canvas.setFrameSize(NSSize(width: fullSize.width / backingScale, height: fullSize.height / backingScale))
        updateLimits()
        if isFit { fit(animated: false) }
    }

    private func updateLimits() {
        minMagnification = min(fitZoom, 1)
        maxMagnification = Self.maximumZoom
    }

    func fit(animated: Bool) {
        isFit = true
        updateLimits()
        if animated {
            animator().magnification = fitZoom
        } else {
            magnification = fitZoom
        }
        report()
    }

    /// `point` is in the clip view's coordinates; the middle of the view when `nil`.
    func setZoom(_ value: CGFloat, at point: NSPoint?) {
        isFit = false
        let center = point ?? NSPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)
        setMagnification(value, centeredAt: center)
        report()
    }

    func toggleZoom(with event: NSEvent) {
        if isFit {
            setZoom(1, at: contentView.convert(event.locationInWindow, from: nil))
        } else {
            fit(animated: true)
        }
    }

    /// Moves the photo with the pointer.
    func pan(with event: NSEvent) {
        var bounds = contentView.bounds
        bounds.origin.x -= event.deltaX / magnification
        bounds.origin.y += event.deltaY / magnification
        contentView.scroll(to: contentView.constrainBoundsRect(bounds).origin)
        reflectScrolledClipView(contentView)
    }

    override func smartMagnify(with event: NSEvent) {
        toggleZoom(with: event)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateLimits()
        if isFit { fit(animated: false) }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        resizeCanvas()
    }

    @objc private func boundsChanged() {
        report()
    }

    @objc private func pinchEnded() {
        isFit = magnification <= fitZoom * 1.01
        report()
    }

    /// Deferred: this can run during a SwiftUI view update, where state mustn't change.
    private func report() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let percent = Int((magnification * 100).rounded())
            let longEdge = max(canvas.frame.width, canvas.frame.height) * magnification * backingScale
            if state.percent != percent { state.percent = percent }
            if state.isFit != isFit { state.isFit = isFit }
            if state.displayedLongEdge != longEdge { state.displayedLongEdge = longEdge }
        }
    }
}

/// Centers the photo when it is smaller than the view.
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var bounds = super.constrainBoundsRect(proposedBounds)
        guard let size = documentView?.frame.size else { return bounds }
        if bounds.width > size.width { bounds.origin.x = (size.width - bounds.width) / 2 }
        if bounds.height > size.height { bounds.origin.y = (size.height - bounds.height) / 2 }
        return bounds
    }
}

private final class ImageCanvas: NSView {
    var image: CGImage? {
        didSet { if image !== oldValue { needsDisplay = true } }
    }

    override var wantsUpdateLayer: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateLayer() {
        layer?.contentsGravity = .resize
        layer?.contents = image
    }

    private var scrollView: ZoomScrollView? {
        enclosingScrollView as? ZoomScrollView
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { scrollView?.toggleZoom(with: event) }
    }

    override func mouseDragged(with event: NSEvent) {
        scrollView?.pan(with: event)
    }
}
