import MetalKit
import SwiftUI

/// The black globe, its light and the dark glass around it. Drawing it also moves everything
/// else along, so the whole window runs on one clock.
struct Globe: Representable {
    let stage: Stage
    /// The dark glass lets the desktop through on a Mac.
    var glass: Bool
    var asleep: Bool

    func makeCoordinator() -> Painter { Painter(stage) }

    private func make(_ painter: Painter) -> MTKView {
        let view = MTKView(frame: .zero, device: painter.device)
        view.delegate = painter
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.autoResizeDrawable = false
        view.preferredFramesPerSecond = 60
        (view.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        #if os(iOS)
        view.isUserInteractionEnabled = false
        #endif
        update(view, painter)
        return view
    }

    private func update(_ view: MTKView, _ painter: Painter) {
        painter.glass = glass
        (view.layer as? CAMetalLayer)?.isOpaque = !glass
        view.isPaused = asleep
    }

    #if os(macOS)
    func makeNSView(context: Context) -> MTKView { make(context.coordinator) }
    func updateNSView(_ view: MTKView, context: Context) { update(view, context.coordinator) }
    #else
    func makeUIView(context: Context) -> MTKView { make(context.coordinator) }
    func updateUIView(_ view: MTKView, context: Context) { update(view, context.coordinator) }
    #endif
}

final class Painter: NSObject, MTKViewDelegate {
    /// In the order the shader expects. See `buf` in Globe.txt.
    private struct Look {
        var matrix = matrix_identity_float4x4
        var opacity: Float = 1, t: Float = 0, flow: Float = 0, lit: Float = 1
        var lens: Float = 0.6, hawk: Float = 0.6, radius: Float = 92, ratio: Float = 2
        var progress: Float = -1, grainy: Float = 1
        var size = SIMD2<Float>(1, 1), center = SIMD2<Float>(0, 0)
        var tint = SIMD4<Float>(0.0296, 0.0296, 0.0328, 1)
        var purple = SIMD4<Float>(90.0 / 255, 47.0 / 255, 176.0 / 255, 1)
    }

    let device = MTLCreateSystemDefaultDevice()
    var glass = false
    private let stage: Stage
    private let queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var last: CFTimeInterval = 0
    /// Share of the screen's own sharpness. Only drops if the graphics chip can't keep up.
    private var detail = 1.0
    private var slow = 0

    init(_ stage: Stage) {
        self.stage = stage
        queue = device?.makeCommandQueue()
        super.init()
        guard let device, let url = Bundle.main.url(forResource: "Globe", withExtension: "txt") else { return }
        do {
            let library = try device.makeLibrary(source: String(contentsOf: url, encoding: .utf8), options: nil)
            let plan = MTLRenderPipelineDescriptor()
            plan.vertexFunction = library.makeFunction(name: "corner")
            plan.fragmentFunction = library.makeFunction(name: "main0")
            plan.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try device.makeRenderPipelineState(descriptor: plan)
        } catch { NSLog("Tachyon can't draw its globe: \(error)") }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    private func visible(_ view: MTKView) -> Bool {
        #if os(macOS)
        view.window?.occlusionState.contains(.visible) ?? false
        #else
        view.window != nil
        #endif
    }

    private func sharpness(_ view: MTKView) -> CGFloat {
        #if os(macOS)
        view.window?.backingScaleFactor ?? 2
        #else
        view.window?.screen.nativeScale ?? view.contentScaleFactor
        #endif
    }

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        stage.step(last == 0 ? 1.0 / 60 : min(0.05, max(0.001, now - last)))
        last = now

        let size = view.bounds.size, ratio = sharpness(view) * detail
        guard visible(view), size.width > 1, size.height > 1, let pipeline else { return }
        let pixels = CGSize(width: (size.width * ratio).rounded(), height: (size.height * ratio).rounded())
        if view.drawableSize != pixels { view.drawableSize = pixels }
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let buffer = queue?.makeCommandBuffer(), let brush = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }

        var look = Look()
        look.t = Float(stage.time)
        look.flow = Float(stage.flow)
        look.radius = Float(stage.radius)
        look.ratio = Float(ratio)
        look.progress = Float(stage.progress)
        look.lit = Float(stage.lit)
        look.size = SIMD2(Float(size.width), Float(size.height))
        look.center = SIMD2(Float(stage.cx), Float(stage.cy))
        look.tint.w = glass ? 0.80 : 1
        brush.setRenderPipelineState(pipeline)
        brush.setFragmentBytes(&look, length: MemoryLayout<Look>.stride, index: 0)
        brush.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        brush.endEncoding()
        buffer.addCompletedHandler { [weak self] done in
            let took = done.gpuEndTime - done.gpuStartTime
            DispatchQueue.main.async { self?.pace(took) }
        }
        buffer.present(drawable)
        buffer.commit()
    }

    private func pace(_ took: Double) {
        slow = took > 0.013 ? slow + 1 : max(0, slow - 1)
        if slow > 40, detail > 0.5 { detail = max(0.5, detail - 0.17); slow = 0 }
    }
}
