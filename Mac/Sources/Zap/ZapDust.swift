import AppKit
import MetalKit
import os

/// Lies over a page while something zapped comes apart, then takes itself away. It draws a picture of the
/// element, so the page itself can already be closing the gap underneath. Clicks go through to the page.
@MainActor
final class ZapDust: MTKView, MTKViewDelegate {
    /// How long until the last of it is gone.
    static let duration = 1.95

    /// Must match `ZapDustParams` in ZapDust.metal.
    private struct Params {
        var view: SIMD2<Float>, origin: SIMD2<Float>, size: SIMD2<Float>, click: SIMD2<Float>
        var grid: SIMD2<UInt32>
        var time: Float, reach: Float
    }

    /// Made once: building the pipeline takes long enough to be felt between the click and the dust.
    private static let gpu: (queue: any MTLCommandQueue, pipeline: any MTLRenderPipelineState)? = {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() else { return nil }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "zapDustVertex")
        d.fragmentFunction = library.makeFunction(name: "zapDustFragment")
        let target = d.colorAttachments[0]!
        target.pixelFormat = .bgra8Unorm
        target.isBlendingEnabled = true
        target.sourceRGBBlendFactor = .one
        target.sourceAlphaBlendFactor = .one
        target.destinationRGBBlendFactor = .oneMinusSourceAlpha
        target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        do { return (queue, try device.makeRenderPipelineState(descriptor: d)) } catch {
            Logger(subsystem: "browsa", category: "zap").error("No dust: \(error.localizedDescription)")
            return nil
        }
    }()

    static func prepare() { _ = gpu }

    private let picture: any MTLTexture
    private let rect: CGRect
    private let click: CGPoint
    private let grid: SIMD2<UInt32>
    private var start: CFTimeInterval?
    private var onFirstFrame: (() -> Void)?

    /// Puts the dust over `page`, showing `image` at `rect` (in the page view, from its top left), and comes back
    /// once it's on screen. False if this Mac can't draw it.
    static func scatter(_ image: CGImage, at rect: CGRect, from click: CGPoint, over page: NSView) async -> Bool {
        guard let gpu, let picture = texture(image, on: gpu.queue.device) else { return false }
        let view = ZapDust(picture: picture, rect: rect, click: click, frame: page.bounds, device: gpu.queue.device)
        (view.layer as? CAMetalLayer)?.colorspace = image.colorSpace
        page.addSubview(view)
        // Gone after its time even if it never got to draw (the window closed or was covered).
        Task { [weak view] in
            try? await Task.sleep(for: .seconds(duration + 1))
            view?.finish()
        }
        await withCheckedContinuation { done in view.onFirstFrame = { done.resume() } }
        return true
    }

    private init(picture: any MTLTexture, rect: CGRect, click: CGPoint, frame: CGRect, device: any MTLDevice) {
        self.picture = picture
        self.rect = rect
        self.click = click
        // Fine enough to be dust, and never more than a Mac draws without noticing.
        let tile = max(2.5, (rect.width * rect.height / 90_000).squareRoot())
        grid = SIMD2(UInt32(max(1, (rect.width / tile).rounded(.up))), UInt32(max(1, (rect.height / tile).rounded(.up))))
        super.init(frame: frame, device: device)
        autoresizingMask = [.width, .height]
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        layer?.isOpaque = false
        preferredFramesPerSecond = 60
        delegate = self
        setAccessibilityElement(false)
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime(), began = start ?? now
        start = began
        let time = now - began
        guard time < Self.duration else { return finish() }
        guard let gpu = Self.gpu, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let commands = gpu.queue.makeCommandBuffer(), let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        let corners = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                       CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)]
        let reach = corners.map { hypot($0.x - click.x, $0.y - click.y) }.max() ?? 1
        var params = Params(view: SIMD2(Float(bounds.width), Float(bounds.height)), origin: SIMD2(Float(rect.minX), Float(rect.minY)),
                            size: SIMD2(Float(rect.width), Float(rect.height)), click: SIMD2(Float(click.x), Float(click.y)),
                            grid: grid, time: Float(time), reach: Float(reach))
        encoder.setRenderPipelineState(gpu.pipeline)
        encoder.setVertexBytes(&params, length: MemoryLayout<Params>.stride, index: 0)
        encoder.setFragmentTexture(picture, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: Int(grid.x * grid.y))
        encoder.endEncoding()
        if onFirstFrame != nil {
            drawable.addPresentedHandler { [weak self] _ in Task { @MainActor in self?.began() } }
        }
        commands.present(drawable)
        commands.commit()
    }

    private func began() {
        onFirstFrame?()
        onFirstFrame = nil
    }

    private func finish() {
        began()
        isPaused = true
        removeFromSuperview()
    }

    private static func texture(_ image: CGImage, on device: any MTLDevice) -> (any MTLTexture)? {
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: image.width, height: image.height, mipmapped: false)
        guard let data = context.data, let texture = device.makeTexture(descriptor: d) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0, withBytes: data, bytesPerRow: context.bytesPerRow)
        return texture
    }
}
