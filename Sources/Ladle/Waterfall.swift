import MetalKit
import SwiftUI

/// Scrolling waterfall. Each row remembers the range it was received on, so old rows stay in the right place after tuning.
struct Waterfall: NSViewRepresentable {
    let scope: Scope, viewport: Viewport, rowHeight: Double
    func makeCoordinator() -> Renderer { Renderer(scope, viewport) }
    func makeNSView(context: Context) -> MTKView {
        let v = MTKView(frame: .zero, device: context.coordinator.device); v.delegate = context.coordinator
        v.colorPixelFormat = .bgra8Unorm; v.preferredFramesPerSecond = 60; return v
    }
    func updateNSView(_ v: MTKView, context: Context) { context.coordinator.rowHeight = rowHeight }

    @MainActor final class Renderer: NSObject, MTKViewDelegate {
        static let rows = 2048   // texture height below must match
        let device = MTLCreateSystemDefaultDevice()!, scope: Scope, viewport: Viewport
        var rowHeight = 1.0
        private let queue: MTLCommandQueue, pipe: MTLRenderPipelineState, levels: MTLTexture, ranges: MTLTexture, colours: MTLTexture
        private var painted: Palette?
        private var head = 0, generation = -1, arrived = 0.0
        private struct Uniforms { var floor, span, head, visible, lo, width, slide, pixels: Float }
        init(_ s: Scope, _ v: Viewport) {
            scope = s; viewport = v; queue = device.makeCommandQueue()!
            let lib = try! device.makeLibrary(source: Self.shader, options: nil), d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: "v"); d.fragmentFunction = lib.makeFunction(name: "f"); d.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipe = try! device.makeRenderPipelineState(descriptor: d)
            let gpu = device
            func texture(_ f: MTLPixelFormat, _ w: Int, _ h: Int = 2048) -> MTLTexture {
                let t = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: false); t.usage = .shaderRead
                return gpu.makeTexture(descriptor: t)!
            }
            levels = texture(.r32Float, Scope.columns); ranges = texture(.rg32Float, 1); colours = texture(.rgba32Float, 256, 1); super.init()
        }
        private func forget() {
            let none = [Float](repeating: 0, count: 2 * Self.rows)
            ranges.replace(region: MTLRegionMake2D(0, 0, 1, Self.rows), mipmapLevel: 0, withBytes: none, bytesPerRow: 8)
        }
        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
        func draw(in view: MTKView) {
            let s = scope.now, t = Viewport.clock()
            if generation != s.generation { generation = s.generation; forget() }
            if painted != Theme.palette {
                let p = Theme.palette; painted = p
                let px = (0..<256).flatMap { k -> [Float] in let c = p.at(Float(k) / 255); return [c.x, c.y, c.z, 1] }
                colours.replace(region: MTLRegionMake2D(0, 0, 256, 1), mipmapLevel: 0, withBytes: px, bytesPerRow: 16 * 256)
            }
            for r in scope.drain() {
                head = (head + 1) % Self.rows; arrived = t
                levels.replace(region: MTLRegionMake2D(0, head, Scope.columns, 1), mipmapLevel: 0, withBytes: r.db, bytesPerRow: 4 * Scope.columns)
                ranges.replace(region: MTLRegionMake2D(0, head, 1, 1), mipmapLevel: 0, withBytes: [r.lo, r.width], bytesPerRow: 8)
            }
            guard let pass = view.currentRenderPassDescriptor, let dr = view.currentDrawable, let c = queue.makeCommandBuffer(), let e = c.makeRenderCommandEncoder(descriptor: pass) else { return }
            let range = viewport.now()
            // Slow sweeps slide in; fast ones already move every frame.
            let slide = s.rowsPerSecond > 0 && s.rowsPerSecond < 30 ? max(0, 1 - (t - arrived) * s.rowsPerSecond) : 0
            var u = Uniforms(floor: s.floor.isNaN ? -80 : s.floor, span: s.span, head: Float(head), visible: Float(min(Double(Self.rows - 2), view.bounds.height / rowHeight)),
                             lo: Float(range.lo), width: Float(range.width), slide: Float(slide), pixels: Float(max(1, view.drawableSize.width)))
            e.setRenderPipelineState(pipe); e.setFragmentTexture(levels, index: 0); e.setFragmentTexture(ranges, index: 1); e.setFragmentTexture(colours, index: 2)
            e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4); e.endEncoding(); c.present(dr); c.commit()
        }
        private static let shader = """
            #include <metal_stdlib>
            using namespace metal;
            struct O { float4 p [[position]]; float2 t; };
            struct U { float floor, span, head, visible, lo, width, slide, pixels; };
            float3 heat(texture2d<float> colours, float k) {
                float p = saturate(k) * 255; uint a = uint(p), b = min(a + 1, 255u);
                return mix(colours.read(uint2(a, 0)).rgb, colours.read(uint2(b, 0)).rgb, p - a);
            }
            vertex O v(uint i [[vertex_id]]) { float2 q = float2(i & 1, i >> 1); O o; o.p = float4(q * 2 - 1, 0, 1); o.t = float2(q.x, 1 - q.y); return o; }
            fragment float4 f(O i [[stage_in]], texture2d<float> t [[texture(0)]], texture2d<float> ranges [[texture(1)]], texture2d<float> colours [[texture(2)]], constant U &u [[buffer(0)]]) {
                int w = t.get_width(), h = t.get_height();
                int y = (int(u.head) - int(i.t.y * u.visible + u.slide) + 2 * h) % h;
                float2 r = ranges.read(uint2(0, y)).rg;
                float x = r.y > 0 ? (u.lo + i.t.x * u.width - r.x) / r.y : -1;
                if (x < 0 || x > 1) return float4(heat(colours, 0) * 0.7, 1);
                // Keep narrow signals visible when several columns share a pixel.
                float cols = u.width / r.y * w / u.pixels, d = -999; int n = clamp(int(ceil(cols)), 1, 8);
                for (int k = 0; k < n; k++) {
                    float c = x * w - 0.5 + (n > 1 ? ((k + 0.5) / n - 0.5) * cols : 0); int a = clamp(int(floor(c)), 0, w - 1), b = min(a + 1, w - 1);
                    d = max(d, mix(t.read(uint2(a, y)).r, t.read(uint2(b, y)).r, saturate(c - a)));
                }
                return float4(heat(colours, (d - u.floor) / u.span), 1);
            }
            """
    }
}
