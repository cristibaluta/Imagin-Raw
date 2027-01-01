import CoreImage
import CoreImage.CIFilterBuiltins
import UniformTypeIdentifiers

extension URL {
    private var photoType: UTType? {
        (try? resourceValues(forKeys: [.contentTypeKey]).contentType) ?? UTType(filenameExtension: pathExtension)
    }

    var isRAW: Bool { photoType?.conforms(to: .rawImage) ?? false }
    var isJPEG: Bool { photoType?.conforms(to: .jpeg) ?? false }
}

/// White balance of a JPEG, relative to the file as it is. 0 and 0 leave it untouched.
/// Both run -100...100, like Camera Raw's incremental temperature and tint.
struct RelativeWhiteBalance: Equatable, Sendable {
    var temperature = 0
    var tint = 0
}

/// A JPEG, made to enter the pipeline like a decoded RAW: upright, at the render size, with its
/// origin at zero. Core Image converts from the file's color profile to its linear working space.
/// The camera's tone curve stays in, so there is no base curve.
struct JPEGSource {
    private let image: CIImage

    /// At full resolution, after orientation.
    var size: CGSize { image.extent.size }

    init?(url: URL) {
        guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]),
              !image.extent.isEmpty, !image.extent.isInfinite else { return nil }
        self.image = image
    }

    func image(scale: Float, temperature: Float, tint: Float) -> CIImage {
        var result = image
        if scale < 1 {
            let bounds = CGRect(x: 0, y: 0, width: max((size.width * CGFloat(scale)).rounded(), 1),
                                height: max((size.height * CGFloat(scale)).rounded(), 1))
            let filter = CIFilter.lanczosScaleTransform()
            // Clamped so that the border doesn't blend with transparency.
            filter.inputImage = image.clampedToExtent()
            filter.scale = scale
            filter.aspectRatio = 1
            result = filter.outputImage?.cropped(to: bounds) ?? image
        }
        if temperature != 0 || tint != 0 {
            // Uncalibrated. A higher source temperature makes the photo warmer.
            let filter = CIFilter.temperatureAndTint()
            filter.inputImage = result
            filter.neutral = CIVector(x: 6500 + CGFloat(temperature) * 30, y: CGFloat(tint))
            filter.targetNeutral = CIVector(x: 6500, y: 0)
            result = filter.outputImage ?? result
        }
        return result
    }
}
