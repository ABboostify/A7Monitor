import MetalKit
import SwiftUI

struct ViewAssist: Equatable {
    var peaking = false
    var zebra = false
    var falseColor = false
    var slog3 = false
    var mirror = false
    var punchIn = false
    var zebraLevel = 95.0
}

/// Must match `Uniforms` in the shader source below.
private struct Uniforms {
    var scale = SIMD2<Float>(1, 1)
    var texel = SIMD2<Float>(0, 0)
    var peaking: Float = 0
    var zebra: Float = 0
    var falseColor: Float = 0
    var slog3: Float = 0
    var mirror: Float = 0
    var zoom: Float = 1
    var pad = SIMD2<Float>(0, 0)
}

/// Draws each frame once, as soon as it is decoded.
@MainActor
final class MonitorRenderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    private let commands: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private var texture: MTLTexture?
    weak var view: MTKView?
    var assist = ViewAssist() {
        didSet { if assist != oldValue { view?.draw() } }
    }
    /// Called on the main thread when the picture's width / height changes.
    var onAspect: ((CGFloat) -> Void)?
    private var aspect: CGFloat = 0

    init?(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        guard let device, let commands = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.shader, options: nil) else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "monitor_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "monitor_fragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        self.device = device
        self.commands = commands
        self.pipeline = pipeline
    }

    func attach(_ view: MTKView) {
        self.view = view
        view.device = device
        view.delegate = self
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.framebufferOnly = true
        view.isPaused = true // no fixed timer: we draw when a frame arrives
        view.enableSetNeedsDisplay = false
        (view.layer as? CAMetalLayer)?.maximumDrawableCount = 2
    }

    /// May be called from any thread. nil clears the screen.
    nonisolated func show(_ texture: MTLTexture?) {
        DispatchQueue.main.async {
            self.texture = texture
            if let texture {
                let aspect = CGFloat(texture.width) / CGFloat(texture.height)
                if aspect != self.aspect {
                    self.aspect = aspect
                    self.onAspect?(aspect)
                }
            }
            self.view?.draw()
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        DispatchQueue.main.async { view.draw() }
    }

    func draw(in view: MTKView) {
        guard view.drawableSize.width > 0, view.drawableSize.height > 0,
              let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let buffer = commands.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        if let texture {
            var u = Uniforms()
            let screen = Float(view.drawableSize.width / view.drawableSize.height)
            let image = Float(texture.width) / Float(texture.height)
            u.scale = image > screen ? SIMD2(1, screen / image) : SIMD2(image / screen, 1)
            u.texel = SIMD2(1 / Float(texture.width), 1 / Float(texture.height))
            u.peaking = assist.peaking ? 1 : 0
            u.zebra = assist.zebra ? Float(assist.zebraLevel / 100) : 0
            u.falseColor = assist.falseColor ? 1 : 0
            u.slog3 = assist.slog3 ? 1 : 0
            u.mirror = assist.mirror ? 1 : 0
            u.zoom = assist.punchIn ? 2 : 1
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }

    // Compiled at launch, so the build does not depend on the separate Metal toolchain.
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float2 scale; float2 texel;
        float peaking; float zebra; float falseColor; float slog3;
        float mirror; float zoom; float2 pad;
    };
    struct Varying { float4 position [[position]]; float2 uv; };

    vertex Varying monitor_vertex(uint id [[vertex_id]], constant Uniforms &u [[buffer(0)]]) {
        float2 c = float2(id & 1, id >> 1);
        Varying out;
        out.position = float4((c * 2.0 - 1.0) * u.scale, 0, 1);
        float2 uv = float2(c.x, 1.0 - c.y);
        if (u.mirror > 0.5) uv.x = 1.0 - uv.x;
        out.uv = (uv - 0.5) / u.zoom + 0.5;
        return out;
    }

    static float luma(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

    static float3 slog3_to_709(float3 v) {
        float3 code = v * 1023.0;
        float3 hi = pow(float3(10.0), (code - 420.0) / 261.5) * 0.19 - 0.01;
        float3 lo = (code - 95.0) * 0.01125 / (171.2102946929 - 95.0);
        float3 lin = select(lo, hi, code >= 171.2102946929);
        float3 rgb = float3(dot(lin, float3( 1.6269, -0.5401, -0.0868)),
                            dot(lin, float3(-0.1785,  1.4179, -0.2394)),
                            dot(lin, float3(-0.0444, -0.1959,  1.2403)));
        rgb = max(rgb, 0.0);
        rgb = rgb / (1.0 + rgb * 0.25);  // soft highlight roll-off
        return saturate(select(1.099 * pow(rgb, float3(0.45)) - 0.099, 4.5 * rgb, rgb < 0.018));
    }

    static float3 false_color(float y) {
        if (y < 0.03) return float3(0.45, 0.0, 0.60);   // crushed
        if (y < 0.10) return float3(0.0, 0.2, 0.9);
        if (y > 0.98) return float3(1.0, 0.0, 0.0);     // clipped
        if (y > 0.92) return float3(1.0, 0.85, 0.0);
        if (y > 0.38 && y < 0.45) return float3(0.1, 0.75, 0.2);  // middle grey
        if (y > 0.52 && y < 0.60) return float3(1.0, 0.55, 0.65); // light skin
        return float3(y);
    }

    fragment float4 monitor_fragment(Varying in [[stage_in]], constant Uniforms &u [[buffer(0)]],
                                     texture2d<float> tex [[texture(0)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float3 raw = tex.sample(s, in.uv).rgb;
        float3 color = u.slog3 > 0.5 ? slog3_to_709(raw) : raw;
        if (u.falseColor > 0.5) color = false_color(luma(raw));

        // Zebra and false colour read the camera's own signal, before the viewing LUT.
        if (u.zebra > 0.0 && luma(raw) >= u.zebra && fmod(in.position.x + in.position.y, 16.0) < 6.0)
            color = float3(0.0);

        if (u.peaking > 0.5) {
            float l = luma(tex.sample(s, in.uv - float2(u.texel.x, 0)).rgb);
            float r = luma(tex.sample(s, in.uv + float2(u.texel.x, 0)).rgb);
            float t = luma(tex.sample(s, in.uv - float2(0, u.texel.y)).rgb);
            float b = luma(tex.sample(s, in.uv + float2(0, u.texel.y)).rgb);
            if (length(float2(r - l, b - t)) > 0.16) color = float3(1.0, 0.1, 0.1);
        }
        return float4(color, 1);
    }
    """
}

struct MonitorSurface: UIViewRepresentable {
    let renderer: MonitorRenderer

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        renderer.attach(view)
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {}
}
