import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Metal
import os
import SwiftXMP

struct PhotoInfo: Sendable {
    /// Core Image's as-shot white balance of a RAW. Not on Camera Raw's scale. 0 for a JPEG.
    let temperature: Double
    let tint: Double
}

struct RenderedImage: @unchecked Sendable {
    let cgImage: CGImage
    /// The photo's size at full resolution, after orientation.
    let fullSize: CGSize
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

/// Renders recipes, one at a time. The decoded photo and the local tone result are kept in GPU
/// memory, so a slider only reruns its own step and the ones after it.
///
/// Pipeline, uncalibrated against Camera Raw; stock Core Image except for `LocalToneFilter`:
/// `CIRAWFilter`, flat and linear (exposure, white balance) → `LocalToneFilter` (highlights, shadows)
/// → `BaseCurve` (Apple's default look) → `CIColorCurves`
/// (blacks, whites, contrast, curves) → `CIVibrance` → `CIColorControls` (saturation)
/// → `CIColorCubeWithColorSpace` (the look's table) → mask overlays.
///
/// A JPEG enters through `JPEGSource` instead of `CIRAWFilter` and has no `BaseCurve`.
actor RenderEngine {
    /// Everything the decoder's output depends on, besides the photo.
    private struct DecodeKey: Equatable {
        let scale, temperature, tint: Float
    }

    private struct ToneKey: Equatable {
        let decode: DecodeKey
        let exposure, shadows, highlights: Double
        let masks: Int
    }

    private enum Source {
        case raw(CIRAWFilter)
        case jpeg(JPEGSource)

        /// The long edge at scale 1. For a RAW, before orientation.
        var longEdge: CGFloat {
            let size = switch self {
            case .raw(let filter): filter.nativeSize
            case .jpeg(let jpeg): jpeg.size
            }
            return max(size.width, size.height)
        }
    }

    /// Decoded pixels, one entry per render size: draft, preview and full resolution.
    private var decoded: [Float: (key: DecodeKey, texture: MTLTexture, image: CIImage)] = [:]
    private let log = Logger(subsystem: "ImaginEditor", category: "render")
    /// Only the latest: its images live in textures the filter reuses.
    private var toned: (key: ToneKey, output: LocalToneFilter.Output)?
    private let localTone: LocalToneFilter?
    private let context: CIContext
    private var source: Source?
    private var baseCurve: BaseCurve?
    private var fullSize = CGSize.zero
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

    func load(_ url: URL) throws -> PhotoInfo {
        source = nil
        baseCurve = nil
        decoded = [:]
        toned = nil
        guard localTone != nil else { throw RenderError.metalUnavailable }

        if url.isJPEG {
            guard let jpeg = JPEGSource(url: url) else { throw RenderError.unsupportedFile(url) }
            source = .jpeg(jpeg)
            asShot = (0, 0)
            fullSize = jpeg.size
            return PhotoInfo(temperature: 0, tint: 0)
        }

        guard let filter = CIRAWFilter(imageURL: url) else { throw RenderError.unsupportedFile(url) }
        source = .raw(filter)
        asShot = (filter.neutralTemperature, filter.neutralTint)
        baseCurve = decodeFlat(filter)
        // Asked of the decoder once, without computing pixels, so every render size reports the same.
        filter.scaleFactor = 1
        fullSize = filter.outputImage?.extent.size ?? filter.nativeSize
        return PhotoInfo(temperature: Double(filter.neutralTemperature),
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
        guard let source else { return nil }
        let adjustments = recipe.adjustments
        let scale = Float(min(1, longEdge / max(source.longEdge, 1)))
        let key: DecodeKey
        switch source {
        case .raw:
            // Camera Raw's Kelvin and tint scales differ from Core Image's; used as-is for now.
            let whiteBalance = recipe.customWhiteBalance
            key = DecodeKey(scale: scale,
                            temperature: whiteBalance.map { Float($0.temperature) } ?? asShot.temperature,
                            tint: whiteBalance.map { Float($0.tint) } ?? asShot.tint)
        case .jpeg:
            // Kelvin values, from a preset for example, don't apply to a JPEG.
            key = DecodeKey(scale: scale,
                            temperature: Float(recipe.jpegWhiteBalance.temperature),
                            tint: Float(recipe.jpegWhiteBalance.tint))
        }

        let clock = ContinuousClock()
        let start = clock.now
        guard var image = decode(source, key) else { return nil }
        let extent = image.extent
        let decodeTime = clock.now - start

        // The decode is linear, so exposure is a plain gain on it and needs no new decode.
        if adjustments.exposure != 0 {
            let filter = CIFilter.exposureAdjust()
            filter.inputImage = image
            filter.ev = Float(adjustments.exposure)
            image = filter.outputImage ?? image
        }

        var shadowsMask: CIImage?
        var highlightsMask: CIImage?
        if adjustments.shadows != 0 || adjustments.highlights != 0 || !masks.isEmpty,
           let output = localToned(image, ToneKey(decode: key, exposure: adjustments.exposure,
                                                  shadows: adjustments.shadows,
                                                  highlights: adjustments.highlights, masks: masks.rawValue)) {
            image = output.image
            shadowsMask = output.shadowsMask
            highlightsMask = output.highlightsMask
        }

        let toneTime = clock.now - start - decodeTime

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
        let total = clock.now - start
        log.debug("\(Int(extent.width))×\(Int(extent.height)): decode \(decodeTime), tone \(toneTime), total \(total)")
        return RenderedImage(cgImage: cgImage, fullSize: fullSize)
    }

    /// The decoder's output for `key`, from GPU memory when nothing it depends on has changed.
    private func decode(_ source: Source, _ key: DecodeKey) -> CIImage? {
        let size = key.scale
        if let entry = decoded[size], entry.key == key { return entry.image }

        let output: CIImage
        switch source {
        case .raw(let filter):
            filter.scaleFactor = key.scale
            filter.neutralTemperature = key.temperature
            filter.neutralTint = key.tint
            guard let decodedRAW = filter.outputImage else { return nil }
            output = decodedRAW
        case .jpeg(let jpeg):
            output = jpeg.image(scale: key.scale, temperature: key.temperature, tint: key.tint)
        }

        let extent = output.extent
        let width = Int(extent.width), height = Int(extent.height)
        var texture = decoded[size]?.texture
        decoded[size] = nil
        // A resized window leaves old preview sizes behind.
        if decoded.count >= 3 { decoded = decoded.filter { $0.key >= 1 } }
        if texture?.width != width || texture?.height != height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
            descriptor.storageMode = .private
            texture = localTone?.queue.device.makeTexture(descriptor: descriptor)
        }

        // Without a texture the frame still renders, it just isn't cached.
        let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        guard let texture, let commands = localTone?.queue.makeCommandBuffer() else { return output }
        context.render(output, to: texture, commandBuffer: commands, bounds: extent, colorSpace: space)
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed,
              let image = CIImage(mtlTexture: texture, options: [.colorSpace: space])?
                  .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY)) else {
            return output
        }
        decoded[size] = (key, texture, image)
        return image
    }

    private func localToned(_ image: CIImage, _ key: ToneKey) -> LocalToneFilter.Output? {
        if let toned, toned.key == key { return toned.output }
        // The filter is about to overwrite the textures behind the previous result.
        toned = nil
        let masks = ToneMasks(rawValue: key.masks)
        let source = "\(key.decode) \(key.exposure)"
        guard let output = localTone?.apply(to: image, source: source, shadows: key.shadows, highlights: key.highlights,
                                            showsShadowsMask: masks.contains(.shadows),
                                            showsHighlightsMask: masks.contains(.highlights),
                                            context: context) else { return nil }
        toned = (key, output)
        return output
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
