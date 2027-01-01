import CoreImage
import CoreImage.CIFilterBuiltins

/// The RAW is decoded flat and linear so that Highlights and Shadows can reach everything the
/// sensor recorded. This curve puts Apple's default look back afterwards. It is measured per photo:
/// the curve that gives the flat decode the same brightness distribution as the default one.
struct BaseCurve {
    /// Top of the input range, sRGB-encoded: a little over 2 stops of headroom above white.
    private static let top = 2.0
    private static let sampleCount = 1024
    private let data: Data

    init?(flat: CIImage, rendered: CIImage, context: CIContext) {
        let from = Self.sortedLuminance(flat, context)
        let to = Self.sortedLuminance(rendered, context)
        guard from.count > 1, from.count == to.count else { return nil }

        var samples = [Float](repeating: 0, count: Self.sampleCount * 3)
        var rank = 0
        let last = from.count - 1
        for i in 1..<Self.sampleCount {
            let x = Float(Double(i) / Double(Self.sampleCount - 1) * Self.top)
            while rank < last && from[rank] < x { rank += 1 }
            let y: Float
            if x > from[last] {
                // Brighter than anything in the photo: roll on to white.
                let t = (x - from[last]) / max(Float(Self.top) - from[last], 1e-4)
                y = to[last] + (1 - to[last]) * min(t, 1)
            } else if rank == 0 {
                y = to[0] * x / max(from[0], 1e-4)
            } else {
                let t = (x - from[rank - 1]) / max(from[rank] - from[rank - 1], 1e-6)
                y = to[rank - 1] + (to[rank] - to[rank - 1]) * min(max(t, 0), 1)
            }
            let value = min(max(y, 0), 1)
            samples[i * 3] = value
            samples[i * 3 + 1] = value
            samples[i * 3 + 2] = value
        }
        data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    func apply(to image: CIImage) -> CIImage {
        let filter = CIFilter.colorCurves()
        filter.inputImage = image
        filter.curvesData = data
        filter.curvesDomain = CIVector(x: 0, y: CGFloat(Self.top))
        filter.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        return filter.outputImage ?? image
    }

    /// sRGB-encoded luminance of every pixel, ascending.
    private static func sortedLuminance(_ image: CIImage, _ context: CIContext) -> [Float] {
        let extent = image.extent.integral
        let width = Int(extent.width), height = Int(extent.height)
        var pixels = [Float](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            context.render(image, toBitmap: buffer.baseAddress!, rowBytes: width * 16, bounds: extent,
                           format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)
        }
        return stride(from: 0, to: pixels.count, by: 4).map { i in
            let y = max(0.2126 * pixels[i] + 0.7152 * pixels[i + 1] + 0.0722 * pixels[i + 2], 0)
            return y <= 0.0031308 ? 12.92 * y : 1.055 * pow(y, 1 / 2.4) - 0.055
        }.sorted()
    }
}
