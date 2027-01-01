import CoreImage
import Metal

/// Runs the local Laplacian kernels in `LocalTone.metal` on the image coming out of the RAW
/// decoder. Not thread-safe; `RenderEngine` owns it.
///
/// The returned images are backed by textures that the next call reuses, so render them first.
final class LocalToneFilter {
    struct Output {
        let image: CIImage
        /// Red channel: 0 untouched ... 1 fully affected. `nil` unless asked for.
        let shadowsMask: CIImage?
        let highlightsMask: CIImage?
    }

    /// Must match `LocalToneParams`.
    private struct Params {
        var shadows: Float = 0
        var highlights: Float = 0
        var sigma: Float = 0.75
        var value: Float = 0
        var spacing: Float = 0
        var first: UInt32 = 0
    }

    /// What a mask in a texture was made from. It doesn't depend on how far the slider is moved.
    private struct MaskKey: Equatable {
        let source: String
        let direction: Float
    }

    private final class Textures {
        var shadowsKey: MaskKey?
        var highlightsKey: MaskKey?
        let width, height: Int
        let source, output, shadowsMask, highlightsMask: MTLTexture
        /// Pyramids, finest first. `guide[0]` is the luminance.
        let guide, remapped, laplacian, toned: [MTLTexture]

        init(width: Int, height: Int, source: MTLTexture, output: MTLTexture, shadowsMask: MTLTexture,
             highlightsMask: MTLTexture, guide: [MTLTexture], remapped: [MTLTexture],
             laplacian: [MTLTexture], toned: [MTLTexture]) {
            self.width = width
            self.height = height
            self.source = source
            self.output = output
            self.shadowsMask = shadowsMask
            self.highlightsMask = highlightsMask
            self.guide = guide
            self.remapped = remapped
            self.laplacian = laplacian
            self.toned = toned
        }
    }

    /// Sampled brightnesses, in stops from middle grey: -9, -8.25 ... 4.5.
    private static let sampleCount = 19
    private static let lowest: Float = -9
    private static let spacing: Float = 0.75

    let queue: MTLCommandQueue
    private let device: MTLDevice
    private let pipelines: [String: MTLComputePipelineState]
    private let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    /// The two sizes used last, newest last: while dragging, the draft and preview sizes alternate.
    private var cache: [Textures] = []

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else { return nil }
        var pipelines: [String: MTLComputePipelineState] = [:]
        for name in ["llLuminance", "llDownsample", "llRemap", "llAccumulate",
                     "llResidual", "llCollapse", "llApply", "llMask"] {
            guard let function = library.makeFunction(name: name),
                  let pipeline = try? device.makeComputePipelineState(function: function) else { return nil }
            pipelines[name] = pipeline
        }
        self.device = device
        self.queue = queue
        self.pipelines = pipelines
    }

    /// `shadows` and `highlights` are slider values, -100...100. `source` identifies the pixels of
    /// `image`, so that masks can be reused. `context` must use `queue`.
    func apply(to image: CIImage, source: String, shadows: Double, highlights: Double,
               showsShadowsMask: Bool, showsHighlightsMask: Bool, context: CIContext) -> Output? {
        let extent = image.extent
        guard let t = textures(width: Int(extent.width), height: Int(extent.height)),
              let batch = Batch(queue) else { return nil }
        context.render(image, to: t.source, commandBuffer: batch.commands, bounds: extent, colorSpace: space)
        guard batch.begin() else { return nil }
        var encoder: MTLComputeCommandEncoder { batch.encoder! }

        run(encoder, "llLuminance", [t.source, t.guide[0]])
        for level in 1..<t.guide.count {
            run(encoder, "llDownsample", [t.guide[level - 1], t.guide[level]])
        }

        // A mask shows the slider's reach even while it is at 0, so it probes with a full move
        // in the direction the slider points (up for Shadows, down for Highlights when at 0).
        let shadowsKey = MaskKey(source: source, direction: shadows < 0 ? -1 : 1)
        let highlightsKey = MaskKey(source: source, direction: highlights > 0 ? 1 : -1)
        let needsShadowsMask = showsShadowsMask && t.shadowsKey != shadowsKey
        let needsHighlightsMask = showsHighlightsMask && t.highlightsKey != highlightsKey
        if needsShadowsMask {
            t.shadowsKey = nil
            let probe = Params(shadows: shadowsKey.direction)
            guard filter(batch, t, probe) else { return nil }
            run(encoder, "llMask", [t.guide[0], t.toned[0], t.shadowsMask])
        }
        if needsHighlightsMask {
            t.highlightsKey = nil
            let probe = Params(highlights: highlightsKey.direction)
            guard filter(batch, t, probe) else { return nil }
            run(encoder, "llMask", [t.guide[0], t.toned[0], t.highlightsMask])
        }

        let isEdited = shadows != 0 || highlights != 0
        if isEdited {
            let params = Params(shadows: Float(shadows / 100), highlights: Float(highlights / 100))
            guard filter(batch, t, params) else { return nil }
            run(encoder, "llApply", [t.source, t.guide[0], t.toned[0], t.output])
        }
        guard batch.finish() else { return nil }
        if needsShadowsMask { t.shadowsKey = shadowsKey }
        if needsHighlightsMask { t.highlightsKey = highlightsKey }

        func wrap(_ texture: MTLTexture, _ colorSpace: Any) -> CIImage? {
            CIImage(mtlTexture: texture, options: [.colorSpace: colorSpace])?
                .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
        }
        return Output(image: isEdited ? wrap(t.output, space) ?? image : image,
                      shadowsMask: showsShadowsMask ? wrap(t.shadowsMask, NSNull()) : nil,
                      highlightsMask: showsHighlightsMask ? wrap(t.highlightsMask, NSNull()) : nil)
    }

    /// Leaves the toned luminance in `t.toned[0]`.
    private func filter(_ batch: Batch, _ t: Textures, _ base: Params) -> Bool {
        var encoder: MTLComputeCommandEncoder { batch.encoder! }
        let top = t.guide.count - 1
        var params = base
        params.spacing = Self.spacing
        for sample in 0..<Self.sampleCount {
            params.value = Self.lowest + Float(sample) * Self.spacing
            params.first = sample == 0 ? 1 : 0
            run(encoder, "llRemap", [t.guide[0], t.remapped[0]], params)
            for level in 0..<top {
                run(encoder, "llDownsample", [t.remapped[level], t.remapped[level + 1]])
                run(encoder, "llAccumulate",
                    [t.remapped[level], t.remapped[level + 1], t.guide[level], t.laplacian[level]], params)
            }
            guard batch.next() else { return false }
        }
        run(encoder, "llResidual", [t.guide[top], t.toned[top]], params)
        for level in stride(from: top - 1, through: 0, by: -1) {
            run(encoder, "llCollapse", [t.laplacian[level], t.toned[level + 1], t.toned[level]])
        }
        return true
    }

    /// A chain of command buffers on one queue, which runs them in order.
    private final class Batch {
        private let queue: MTLCommandQueue
        private(set) var commands: MTLCommandBuffer
        private(set) var encoder: MTLComputeCommandEncoder?
        private var committed: [MTLCommandBuffer] = []

        init?(_ queue: MTLCommandQueue) {
            guard let commands = queue.makeCommandBuffer() else { return nil }
            self.queue = queue
            self.commands = commands
        }

        func begin() -> Bool {
            encoder = commands.makeComputeCommandEncoder()
            return encoder != nil
        }

        /// Submits what is encoded and starts the next buffer.
        func next() -> Bool {
            commit()
            guard let following = queue.makeCommandBuffer() else { return false }
            commands = following
            return begin()
        }

        /// Submits the rest and waits. False if any buffer failed.
        func finish() -> Bool {
            commit()
            committed.last?.waitUntilCompleted()
            return committed.allSatisfy { $0.status == .completed }
        }

        private func commit() {
            encoder?.endEncoding()
            encoder = nil
            commands.commit()
            committed.append(commands)
        }
    }

    /// Dispatches over the last texture, which is the one written.
    private func run(_ encoder: MTLComputeCommandEncoder, _ name: String, _ textures: [MTLTexture],
                     _ params: Params? = nil) {
        let pipeline = pipelines[name]!
        encoder.setComputePipelineState(pipeline)
        for (index, texture) in textures.enumerated() {
            encoder.setTexture(texture, index: index)
        }
        if var params {
            encoder.setBytes(&params, length: MemoryLayout<Params>.stride, index: 0)
        }
        let target = textures[textures.count - 1]
        let width = pipeline.threadExecutionWidth
        encoder.dispatchThreads(
            MTLSize(width: target.width, height: target.height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: width,
                                           height: pipeline.maxTotalThreadsPerThreadgroup / width, depth: 1))
    }

    private func textures(width: Int, height: Int) -> Textures? {
        if let index = cache.firstIndex(where: { $0.width == width && $0.height == height }) {
            let found = cache.remove(at: index)
            cache.append(found)
            return found
        }
        if cache.count > 1 { cache.removeFirst() }

        func make(_ format: MTLPixelFormat, _ width: Int, _ height: Int) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
            descriptor.storageMode = .private
            return device.makeTexture(descriptor: descriptor)
        }

        // Stop while the short side is still about 16 px, so every preview size looks alike.
        var sizes = [(width, height)]
        while min(sizes.last!.0, sizes.last!.1) >= 32 {
            let (w, h) = sizes.last!
            sizes.append(((w + 1) / 2, (h + 1) / 2))
        }
        func pyramid() -> [MTLTexture]? {
            let levels = sizes.compactMap { make(.r32Float, $0.0, $0.1) }
            return levels.count == sizes.count ? levels : nil
        }

        guard let source = make(.rgba16Float, width, height),
              let output = make(.rgba16Float, width, height),
              let shadowsMask = make(.rgba8Unorm, width, height),
              let highlightsMask = make(.rgba8Unorm, width, height),
              let guide = pyramid(), let remapped = pyramid(),
              let laplacian = pyramid(), let toned = pyramid() else { return nil }
        let created = Textures(width: width, height: height, source: source, output: output,
                            shadowsMask: shadowsMask, highlightsMask: highlightsMask,
                            guide: guide, remapped: remapped, laplacian: laplacian, toned: toned)
        cache.append(created)
        return created
    }
}
