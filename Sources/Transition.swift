import AppKit
import AVFoundation
import Metal
import QuartzCore
import CoreVideo

// The incoming and outgoing players keep running under the glass wipe.
enum TransitionStyle: String {
    case none, glassOuter
    var duration: Double { self == .none ? 0 : 0.7 }
    static var saved: TransitionStyle {
        let raw = Prefs.d.string(forKey: "transition") ?? "glassOuter"
        return raw == "none" ? .none : .glassOuter   // older saved styles map to glass outer
    }
}

private struct TUniforms {
    var mapA, mapB: SIMD4<Float>
    var res: SIMD2<Float>
    var center: SIMD2<Float>
    var k: Float
    var time: Float
}

/// Device, pipeline and texture cache, made once on first use.
@MainActor
final class TransitionGPU {
    static let shared: TransitionGPU? = TransitionGPU()
    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    let sampler: MTLSamplerState
    let cache: CVMetalTextureCache

    private init?() {
        guard let dev = MTLCreateSystemDefaultDevice(), let q = dev.makeCommandQueue() else { return nil }
        do {
            let lib = try dev.makeLibrary(source: transitionShaderSource, options: nil)
            let pd = MTLRenderPipelineDescriptor()
            pd.vertexFunction = lib.makeFunction(name: "tv")
            pd.fragmentFunction = lib.makeFunction(name: "tf")
            pd.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try dev.makeRenderPipelineState(descriptor: pd)
        } catch {
            log.error("transition shader failed: \(String(describing: error), privacy: .public)")
            return nil
        }
        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear; sd.magFilter = .linear
        sd.sAddressMode = .clampToEdge; sd.tAddressMode = .clampToEdge
        guard let s = dev.makeSamplerState(descriptor: sd) else { return nil }
        var c: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, dev, nil, &c)
        guard let c else { return nil }
        device = dev; queue = q; sampler = s; cache = c
    }
}

/// One running transition on one screen.
@MainActor
final class TransitionRun: NSObject {
    private let gpu: TransitionGPU
    private let host: NSView
    private let style: TransitionStyle
    private let center: CGPoint
    private let mapA, mapB: SIMD4<Float>
    private let metal = CAMetalLayer()
    private let outA: AVPlayerItemVideoOutput, outB: AVPlayerItemVideoOutput
    private var itemA: AVPlayerItem, itemB: AVPlayerItem
    private let playerA: AVPlayer, playerB: AVPlayer
    private var texA: CVMetalTexture?, texB: CVMetalTexture?
    private var link: CADisplayLink?
    private var created: CFTimeInterval?
    private var start: CFTimeInterval?
    private var onDone: (() -> Void)?
    private var done = false

    init?(host: NSView, from a: AVPlayer, to b: AVPlayer, style: TransitionStyle, center: CGPoint, mapA: SIMD4<Float>, mapB: SIMD4<Float>, onDone: @escaping () -> Void) {
        guard style != .none, let gpu = TransitionGPU.shared, let ia = a.currentItem, let ib = b.currentItem else { return nil }
        self.mapA = mapA; self.mapB = mapB
        self.gpu = gpu; self.host = host; self.style = style; self.center = center; self.onDone = onDone
        let attrs: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                    kCVPixelBufferMetalCompatibilityKey as String: true]
        outA = AVPlayerItemVideoOutput(pixelBufferAttributes: attrs)
        outB = AVPlayerItemVideoOutput(pixelBufferAttributes: attrs)
        itemA = ia; itemB = ib; playerA = a; playerB = b
        super.init()
        ia.add(outA); ib.add(outB)
        let scale = host.window?.backingScaleFactor ?? 2
        metal.device = gpu.device
        metal.pixelFormat = .bgra8Unorm
        metal.framebufferOnly = true
        metal.isOpaque = true
        metal.contentsScale = scale
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metal.frame = host.bounds
        metal.drawableSize = CGSize(width: host.bounds.width * scale, height: host.bounds.height * scale)
        let l = host.displayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    private func pull(_ out: AVPlayerItemVideoOutput, force: Bool) -> CVMetalTexture? {
        let t = out.itemTime(forHostTime: CACurrentMediaTime())
        guard force || out.hasNewPixelBuffer(forItemTime: t),
              let pb = out.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) else { return nil }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        var tex: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, gpu.cache, pb, nil, .bgra8Unorm, w, h, 0, &tex)
        return tex
    }

    /// The looper swaps in a fresh copy of the clip at each loop end: keep the frame tap on the copy that is playing.
    private func follow() {
        if let c = playerA.currentItem, c !== itemA { itemA.remove(outA); c.add(outA); itemA = c }
        if let c = playerB.currentItem, c !== itemB { itemB.remove(outB); c.add(outB); itemB = c }
    }

    @objc private func tick(_ l: CADisplayLink) {
        guard !done else { return }
        follow()
        if let t = pull(outA, force: texA == nil) { texA = t }
        if let t = pull(outB, force: texB == nil) { texB = t }
        let now = CACurrentMediaTime()
        if created == nil { created = now }
        if start == nil {
            guard texA != nil, texB != nil else {
                if now - created! > 1.0 {
                    let ta = outA.itemTime(forHostTime: now), tb = outB.itemTime(forHostTime: now)
                    log.notice("transition: no frames (A=\(self.texA != nil) B=\(self.texB != nil) tA=\(ta.seconds) tB=\(tb.seconds) stA=\(self.itemA.status.rawValue) stB=\(self.itemB.status.rawValue) newA=\(self.outA.hasNewPixelBuffer(forItemTime: ta)) newB=\(self.outB.hasNewPixelBuffer(forItemTime: tb))), instant swap")
                    finish()
                }
                return
            }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            metal.frame = host.bounds
            host.layer?.addSublayer(metal)
            CATransaction.commit()
            start = now
            log.notice("transition \(self.style.rawValue, privacy: .public) starts after \(Int((now - (self.created ?? now)) * 1000)) ms")
        }
        let t = (now - start!) / style.duration
        if t >= 1 { finish(); return }
        draw(k: Float(0.5 - 0.5 * cos(Double.pi * t)), time: Float(now - start!))
    }

    // Core Video owns the backing buffers. Retain their immutable handles until
    // the GPU finishes even if the next display tick replaces both frames.
    private struct FrameLease: @unchecked Sendable {
        let a: CVMetalTexture
        let b: CVMetalTexture
    }

    private func draw(k: Float, time: Float) {
        guard let texA, let texB, let ta = CVMetalTextureGetTexture(texA), let tb = CVMetalTextureGetTexture(texB),
              let drawable = metal.nextDrawable(), let cb = gpu.queue.makeCommandBuffer() else { return }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = drawable.texture
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        var u = TUniforms(mapA: mapA, mapB: mapB, res: SIMD2(Float(drawable.texture.width), Float(drawable.texture.height)),
                          center: SIMD2(Float(center.x), Float(center.y)),
                          k: k, time: time)
        enc.setRenderPipelineState(gpu.pipeline)
        enc.setFragmentBytes(&u, length: MemoryLayout<TUniforms>.stride, index: 0)
        enc.setFragmentTexture(ta, index: 0)
        enc.setFragmentTexture(tb, index: 1)
        enc.setFragmentSamplerState(gpu.sampler, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        let lease = FrameLease(a: texA, b: texB)
        cb.addCompletedHandler { _ in withExtendedLifetime(lease) {} }
        cb.present(drawable)
        cb.commit()
    }

    /// Ends now (also used when a new change interrupts this one).
    func finish() {
        guard !done else { return }
        done = true
        link?.invalidate(); link = nil
        itemA.remove(outA); itemB.remove(outB)
        texA = nil; texB = nil
        CATransaction.begin(); CATransaction.setDisableActions(true)
        onDone?()
        metal.removeFromSuperlayer()
        CATransaction.commit()
        onDone = nil
        CVMetalTextureCacheFlush(gpu.cache, 0)
    }
}

private let transitionShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct U { float4 mapA; float4 mapB; float2 res; float2 center; float k; float time; };
struct VO { float4 pos [[position]]; };

vertex VO tv(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    VO o; o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0); return o;
}

float sq(float x) { return x * x; }
float h21(float2 p) { p = fract(p * float2(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
// Sample precisely the same crop as the desktop layer and frame editor.
float3 framed(texture2d<float> t, sampler s, float2 uv, float4 mapping) {
    float2 q = uv * mapping.xy + mapping.zw;
    if (any(q < 0.0) || any(q > 1.0)) return float3(0);
    return t.sample(s, q).rgb;
}
float maxCorner(float2 c, float2 r) {
    return max(max(length(c), length(c - float2(r.x, 0))), max(length(c - float2(0, r.y)), length(c - r)));
}

#define ARGS float2 p, float2 uv, constant U& u, texture2d<float> A, texture2d<float> B, sampler smp
#define PASS p, uv, u, A, B, smp
#define IA(q) framed(A, smp, (q), u.mapA)
#define IB(q) framed(B, smp, (q), u.mapB)

// Glass wipe bent into a closing ring
float3 fxGlassOuter(ARGS) {
    float m = min(u.res.x, u.res.y); float2 cp = u.center * u.res;
    float2 dv = p - cp; float dl = max(length(dv), 1e-3); float2 dir = dv / dl; float d = dl / m;
    float hw = 0.075; float mr = maxCorner(cp, u.res) / m;
    float R = mix(mr + hw + 0.02, -hw - 0.02, u.k);
    float e = -(d - R) / hw;               // > 0 ahead of the glass (inside, old), < 0 behind (outside, new)
    if (abs(e) > 1.0) {
        float3 o = e > 0.0 ? IA(uv) : IB(uv);
        float sh = exp(-(abs(e) - 1.0) * hw / 0.05);
        return o * (1.0 - 0.38 * sh);
    }
    float an = asin(clamp(e, -1.0, 1.0));
    float off = -sin(an) * (0.5 + 0.5 * abs(e)) * hw * 1.5;
    float mixk = 1.0 - smoothstep(-0.35, 0.35, e);
    float3 r = float3(0);
    for (int i = 0; i < 6; i++) {
        float2 q = (p - dir * (off + (float(i) - 2.5) * 0.0032 * (1.0 + 2.0 * e * e)) * m) / u.res;
        r += mix(IA(q), IB(q), mixk);
    }
    r /= 6.0;
    float fr = pow(abs(e), 5.0);
    float3 o = r * (1.08 - 0.40 * fr) + 0.025;
    o += 0.30 * exp(-sq((e + 0.52) / 0.04)) + 0.06 * exp(-sq((e + 0.52) / 0.22));
    o += 0.45 * exp(-sq((abs(e) - 0.975) / 0.03));
    o *= 1.0 - 0.45 * exp(-sq((e - 0.82) / 0.07));
    return o;
}

fragment float4 tf(VO in [[stage_in]], constant U& u [[buffer(0)]],
                   texture2d<float> A [[texture(0)]], texture2d<float> B [[texture(1)]], sampler smp [[sampler(0)]]) {
    float2 p = in.pos.xy; float2 uv = p / u.res;
    float3 o = fxGlassOuter(PASS);
    o += (h21(p + fract(u.time) * 61.0) - 0.5) / 255.0;
    return float4(saturate(o), 1.0);
}
"""
