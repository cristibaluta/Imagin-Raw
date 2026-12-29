//
//  MacZoomImageView.swift
//  Imagin Raw
//
//  Created by Cristian Baluta on 18/10/2026.
//

#if os(macOS)
import AppKit

/// Shows an image at 100% pixel size, panned by a normalized position.
final class MacZoomImageView: NSView {
    private let contentLayer = CALayer()
    private var pixelSize: CGSize = .zero

    var position = CGPoint(x: 0.5, y: 0.5) {
        didSet { updateContentFrame() }
    }

    var image: NSImage? {
        didSet {
            if let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                pixelSize = CGSize(width: cg.width, height: cg.height)
                // A layer is SDR by default: anything above 1.0 is hard-clipped ("burned").
                // HDR decodes are 16-bit float extended-range, so opt the layer in to EDR
                // and give it a float backing store.
                let isFloat = cg.bitsPerComponent > 8 || cg.bitmapInfo.contains(.floatComponents)
                contentLayer.wantsExtendedDynamicRangeContent = isFloat
                contentLayer.contentsFormat = isFloat ? .RGBA16Float : .RGBA8Uint
                contentLayer.contents = cg
            } else {
                pixelSize = .zero
                contentLayer.contents = nil
            }
            updateContentFrame()
        }
    }

    /// Fraction of the image (per axis) currently visible, 0...1.
    var visibleFraction: CGSize {
        guard pixelSize.width > 0, pixelSize.height > 0 else {
            return CGSize(width: 1, height: 1)
        }
        return CGSize(width: min(1, bounds.width / pixelSize.width),
                      height: min(1, bounds.height / pixelSize.height))
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        contentLayer.anchorPoint = .zero
        layer?.addSublayer(contentLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        updateContentFrame()
    }

    private func updateContentFrame() {
        let overflowX = max(0, pixelSize.width - bounds.width)
        let overflowY = max(0, pixelSize.height - bounds.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentLayer.bounds = CGRect(origin: .zero, size: pixelSize)
        // Layer origin is bottom-left; position.y = 0 means top of the image
        contentLayer.position = CGPoint(x: -overflowX * position.x,
                                        y: bounds.height - pixelSize.height + overflowY * position.y)
        CATransaction.commit()
    }
}
#endif
