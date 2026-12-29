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

    var errorDescription: String? {
        switch self {
        case .unsupportedFile(let url): "Core Image can't decode \(url.lastPathComponent)."
        }
    }
}

/// Decodes the RAW once and renders recipes at preview size, one at a time.
///
/// Pipeline, all stock Core Image and uncalibrated against Camera Raw:
/// `CIRAWFilter` (exposure, white balance) → `CIHighlightShadowAdjust` → `CIColorCurves`
/// (blacks, whites, contrast, curves) → `CIVibrance` → `CIColorControls` (saturation)
/// → `CIColorCubeWithColorSpace` (the look's table).
actor RenderEngine {
    private let context = CIContext(options: [.cacheIntermediates: false, .name: "Imagin Editor"])
    private var raw: CIRAWFilter?
    private var asShot: (temperature: Float, tint: Float) = (5000, 0)
    private var cube: (key: String, data: Data, space: CGColorSpace)?
    private let outputSpace = CGColorSpace(name: CGColorSpace.displayP3)!

    func load(_ url: URL) throws -> RawInfo {
        raw = nil
        guard let filter = CIRAWFilter(imageURL: url) else { throw RenderError.unsupportedFile(url) }
        raw = filter
        asShot = (filter.neutralTemperature, filter.neutralTint)
        return RawInfo(nativeSize: filter.nativeSize,
                       temperature: Double(filter.neutralTemperature),
                       tint: Double(filter.neutralTint))
    }

    func render(_ recipe: RenderRecipe, longEdge: CGFloat) -> RenderedImage? {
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

        if adjustments.shadows != 0 || adjustments.highlights < 0 {
            let filter = CIFilter.highlightShadowAdjust()
            filter.inputImage = image
            filter.radius = Float(max(extent.width, extent.height) * 0.01)
            filter.shadowAmount = Float(adjustments.shadows / 100)
            filter.highlightAmount = Float(1 + min(adjustments.highlights, 0) / 100)
            image = filter.outputImage ?? image
        }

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

        guard let cgImage = context.createCGImage(image, from: extent, format: .RGBA8, colorSpace: outputSpace) else {
            return nil
        }
        return RenderedImage(cgImage: cgImage)
    }
}
