import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import SwiftXMP

struct RawInfo: Sendable {
    /// Before orientation.
    let nativeSize: CGSize
    /// Core Image's as-shot white balance. Not on Camera Raw's scale.
    let temperature: Double
    let tint: Double
}

struct RenderedImage: @unchecked Sendable {
    let cgImage: CGImage
}

enum RenderError: LocalizedError {
    case unsupportedFile(URL)
    case metalUnavailable

    var errorDescription: String? {
        switch self {
        case .unsupportedFile(let url): "Core Image can't decode \(url.lastPathComponent)."
        case .metalUnavailable: "The Metal kernels for Highlights and Shadows couldn't be loaded."
        }
    }
}

/// Decodes the RAW once and renders recipes at preview size, one at a time.
///
/// Pipeline, uncalibrated against Camera Raw; stock Core Image except for `LocalToneFilter`:
/// `CIRAWFilter`, flat and linear (exposure, white balance) → `LocalToneFilter` (highlights, shadows)
/// → `BaseCurve` (Apple's default look) → `CIColorCurves`
/// (blacks, whites, contrast, curves) → `CIVibrance` → `CIColorControls` (saturation)
/// → `CIColorCubeWithColorSpace` (the look's table) → mask overlays.
actor RenderEngine {
    private let localTone: LocalToneFilter?
    private let context: CIContext
    private var raw: CIRAWFilter?
    private var baseCurve: BaseCurve?
    private var asShot: (temperature: Float, tint: Float) = (5000, 0)
    private var cube: (key: String, data: Data, space: CGColorSpace)?
    private let outputSpace = CGColorSpace(name: CGColorSpace.displayP3)!

    init() {
        let localTone = LocalToneFilter()
        self.localTone = localTone
        let options: [CIContextOption: Any] = [.cacheIntermediates: false, .name: "Imagin Editor"]
        // Core Image and the tone kernels share a queue, so their work stays in order.
        context = localTone.map { CIContext(mtlCommandQueue: $0.queue, options: options) }
            ?? CIContext(options: options)
    }

    func load(_ url: URL) throws -> RawInfo {
        raw = nil
        guard localTone != nil else { throw RenderError.metalUnavailable }
        guard let filter = CIRAWFilter(imageURL: url) else { throw RenderError.unsupportedFile(url) }
        raw = filter
        asShot = (filter.neutralTemperature, filter.neutralTint)
        baseCurve = decodeFlat(filter)
        return RawInfo(nativeSize: filter.nativeSize,
                       temperature: Double(filter.neutralTemperature),
                       tint: Double(filter.neutralTint))
    }

    /// Switches the decoder to flat, unclipped, linear output and measures the curve that leads
    /// back to its default rendering.
    private func decodeFlat(_ filter: CIRAWFilter) -> BaseCurve? {
        filter.scaleFactor = Float(min(1, 512 / max(filter.nativeSize.width, filter.nativeSize.height, 1)))
        let rendered = filter.outputImage
        filter.boostAmount = 0
        filter.shadowBias = 0
        filter.localToneMapAmount = 0
        filter.isGamutMappingEnabled = false
        filter.extendedDynamicRangeAmount = 2
        guard let rendered, let flat = filter.outputImage else { return nil }
        return BaseCurve(flat: flat, rendered: rendered, context: context)
    }

    func render(_ recipe: RenderRecipe, longEdge: CGFloat, masks: ToneMasks = []) -> RenderedImage? {
        guard let raw else { return nil }
        let adjustments = recipe.adjustments
        let native = max(raw.nativeSize.width, raw.nativeSize.height)
        let scale = Float(min(1, longEdge / max(native, 1)))
        if raw.scaleFactor != scale { raw.scaleFactor = scale }
        raw.exposure = Float(adjustments.exposure)
        // Camera Raw's Kelvin and tint scales differ from Core Image's; used as-is for now.
        let whiteBalance = recipe.customWhiteBalance
        raw.neutralTemperature = whiteBalance.map { Float($0.temperature) } ?? asShot.temperature
        raw.neutralTint = whiteBalance.map { Float($0.tint) } ?? asShot.tint

        guard var image = raw.outputImage else { return nil }
        let extent = image.extent

        var shadowsMask: CIImage?
        var highlightsMask: CIImage?
        if adjustments.shadows != 0 || adjustments.highlights != 0 || !masks.isEmpty,
           let output = localTone?.apply(to: image, shadows: adjustments.shadows,
                                         highlights: adjustments.highlights,
                                         showsShadowsMask: masks.contains(.shadows),
                                         showsHighlightsMask: masks.contains(.highlights),
                                         context: context) {
            image = output.image
            shadowsMask = output.shadowsMask
            highlightsMask = output.highlightsMask
        }

        image = baseCurve?.apply(to: image) ?? image

        if let curves = ToneCurves.curvesData(for: recipe) {
            let filter = CIFilter.colorCurves()
            filter.inputImage = image
            filter.curvesData = curves
            filter.curvesDomain = CIVector(x: 0, y: 1)
            filter.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
            image = filter.outputImage ?? image
        }

        if adjustments.vibrance != 0 {
            let filter = CIFilter.vibrance()
            filter.inputImage = image
            filter.amount = Float(adjustments.vibrance / 100)
            image = filter.outputImage ?? image
        }

        if adjustments.saturation != 0 {
            let filter = CIFilter.colorControls()
            filter.inputImage = image
            filter.saturation = Float(1 + adjustments.saturation / 100)
            filter.brightness = 0
            filter.contrast = 1
            image = filter.outputImage ?? image
        }

        if let table = recipe.lookTable, let id = recipe.lookTableID, recipe.lookTableAmount > 0 {
            let amount = recipe.lookTableAmount
            let key = "\(id)@\(amount)"
            if cube?.key != key {
                cube = (key, LookCube.data(for: table, amount: amount), LookCube.colorSpace(for: table))
            }
            if let cube {
                let filter = CIFilter.colorCubeWithColorSpace()
                filter.inputImage = image
                filter.cubeDimension = Float(table.divisions)
                filter.cubeData = cube.data
                filter.colorSpace = cube.space
                image = filter.outputImage ?? image
            }
        }

        if let shadowsMask {
            image = overlay(CIColor(red: 0.1, green: 0.4, blue: 1), on: image, mask: shadowsMask)
        }
        if let highlightsMask {
            image = overlay(CIColor(red: 1, green: 0.15, blue: 0.1), on: image, mask: highlightsMask)
        }

        // Not deferred: the tone filter's textures are reused by the next render.
        guard let cgImage = context.createCGImage(image, from: extent, format: .RGBA8, colorSpace: outputSpace,
                                                  deferred: false) else {
            return nil
        }
        return RenderedImage(cgImage: cgImage)
    }

    /// Tints `image` where `mask` is set, up to 75 % so the photo stays visible.
    private func overlay(_ color: CIColor, on image: CIImage, mask: CIImage) -> CIImage {
        let strength = CIFilter.colorMatrix()
        strength.inputImage = mask
        strength.rVector = CIVector(x: 0.75, y: 0, z: 0, w: 0)
        let blend = CIFilter.blendWithRedMask()
        blend.inputImage = CIImage(color: color).cropped(to: image.extent)
        blend.backgroundImage = image
        blend.maskImage = strength.outputImage
        return blend.outputImage ?? image
    }
}
