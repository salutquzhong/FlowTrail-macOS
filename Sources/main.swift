import AppKit
import IOSurface
import Metal
import QuartzCore

// FlowTrail v2
//
// Rendering pipeline (deliberately free of blocking calls):
//   Trail samples -> Catmull-Rom curve -> ribbon mesh -> Metal render into an
//   IOSurface we own -> assigned to a CALayer's `contents`.
//
// No CAMetalLayer / nextDrawable(): its drawable pool is recycled by the
// WindowServer and nextDrawable() can block the main thread for up to 1 s.

// MARK: - Palettes & math

let trailColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

struct Palette {
    let name: String
    let stops: [Double]
    let rgb: [[Double]]

    func rgbAt(_ u: Double) -> SIMD3<Float> {
        let x = min(1.0, max(0.0, u))
        let i = min(stops.count - 2, max(0, (stops.firstIndex(where: { $0 >= x }) ?? stops.count - 1) - 1))
        let t = (x - stops[i]) / max(1e-9, stops[i + 1] - stops[i])
        func ch(_ c: Int) -> Float { Float((rgb[i][c] * (1 - t) + rgb[i + 1][c] * t) / 255.0) }
        return SIMD3<Float>(ch(0), ch(1), ch(2))
    }
}

let palettes: [Palette] = [
    Palette(name: "原版 · 紫蓝青", stops: [0, 0.52, 1], rgb: [[150, 74, 255], [70, 110, 255], [65, 225, 255]]),
    Palette(name: "Pink Blue · 粉蓝", stops: [0, 0.68, 1], rgb: [[184, 86, 205], [247, 116, 174], [112, 205, 238]]),
    Palette(name: "Rose Lavender · 玫瑰薰衣草", stops: [0, 0.56, 0.84, 1], rgb: [[158, 88, 137], [244, 116, 166], [203, 158, 226], [244, 222, 239]]),
    Palette(name: "Emerald · 翡翠", stops: [0, 0.56, 1], rgb: [[35, 112, 103], [55, 190, 126], [160, 235, 190]]),
    Palette(name: "Refined Spectrum · 柔和光谱", stops: [0, 0.18, 0.36, 0.54, 0.72, 0.87, 1], rgb: [[142, 82, 158], [207, 88, 128], [225, 151, 78], [88, 177, 127], [70, 169, 195], [88, 112, 202], [178, 132, 218]]),
    Palette(name: "Bright Spectrum · 明亮光谱", stops: [0, 0.14, 0.28, 0.42, 0.57, 0.72, 0.86, 1], rgb: [[192, 82, 248], [250, 74, 174], [255, 104, 82], [255, 207, 62], [69, 224, 126], [56, 207, 245], [92, 158, 202], [112, 190, 224]]),
    Palette(name: "Sky Spectrum · 天蓝光谱", stops: [0, 0.14, 0.28, 0.42, 0.57, 0.72, 0.86, 1], rgb: [[192, 82, 248], [250, 74, 174], [255, 104, 82], [255, 207, 62], [69, 224, 126], [56, 207, 245], [65, 174, 240], [104, 204, 255]])
]

@inline(__always) func mix(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
    CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
}

@inline(__always) func dist(_ a: CGPoint, _ b: CGPoint) -> Double {
    hypot(Double(b.x - a.x), Double(b.y - a.y))
}

/// Width profile along the trail (0 = tail, 1 = cursor head). Mirrored in the shader.
func trailWidthFactor(_ u: Double) -> Double {
    let join = 0.20
    if u <= join { return 0.10 + 0.90 * pow(max(0, u), 0.72) }
    let a = 0.10 + 0.90 * pow(join, 0.72)
    let slope = 0.90 * 0.72 * pow(join, -0.28)
    let len = 1.0 - join
    let k = (slope * len / (0.46 - a) - 1.0) / len
    let d = u - join
    return a + slope * d / (1.0 + k * d)
}

func paddedBounds(_ pts: [CGPoint], pad: CGFloat = 12) -> CGRect {
    var minX = pts[0].x, maxX = pts[0].x, minY = pts[0].y, maxY = pts[0].y
    for p in pts {
        minX = min(minX, p.x); maxX = max(maxX, p.x)
        minY = min(minY, p.y); maxY = max(maxY, p.y)
    }
    return CGRect(x: minX - pad, y: minY - pad, width: maxX - minX + 2 * pad, height: maxY - minY + 2 * pad)
}

// MARK: - Trail geometry

struct Sample {
    let p: CGPoint
    let time: Double
}

final class Trail {
    private(set) var points: [Sample] = []
    private(set) var lastMove = 0.0
    let lifetime = 0.560
    let maxSamples = 240

    func reset() {
        points.removeAll(keepingCapacity: true)
        lastMove = 0
    }

    /// Begin a new gesture. Small wake distances connect from the resting
    /// position; large jumps are capped so no long bar pops in.
    func begin(from previous: CGPoint?, to current: CGPoint, at now: Double) {
        reset()
        if let previous {
            let d = dist(previous, current)
            if d >= 1.0 {
                let start: CGPoint
                if d <= 36.0 {
                    start = previous
                } else {
                    let r = 24.0 / d
                    start = CGPoint(x: current.x - (current.x - previous.x) * r,
                                    y: current.y - (current.y - previous.y) * r)
                }
                let t0 = now - 0.008
                points.append(Sample(p: start, time: t0))
                lastMove = t0
            }
        }
        record(current, at: now)
    }

    func record(_ p: CGPoint, at now: Double) {
        guard let old = points.last?.p else {
            points.append(Sample(p: p, time: now))
            lastMove = now
            return
        }
        let d = dist(old, p)
        guard d >= 1.5 else { return }

        // If the user paused briefly before moving again, commit the spatial
        // retraction already shown on screen so the tail never jumps backward.
        let prevIdle = max(0, now - lastMove)
        if prevIdle > 0.016 {
            trimFrontByArcFraction(min(1.0, prevIdle / lifetime))
        }

        let span = max(0.001, min(0.05, now - lastMove))
        let baseT = now - span
        if d > 18.0 {
            let steps = min(10, max(2, Int(ceil(d / 14.0))))
            for i in 1...steps {
                let u = Double(i) / Double(steps)
                points.append(Sample(p: mix(old, p, u), time: baseT + span * u))
            }
        } else {
            points.append(Sample(p: p, time: now))
        }
        lastMove = now

        let cutoff = now - lifetime
        var drop = 0
        while drop + 1 < points.count && points[drop + 1].time < cutoff { drop += 1 }
        if drop > 0 { points.removeFirst(drop) }
        if points.count > maxSamples { points.removeFirst(points.count - maxSamples) }
    }

    /// Permanently trims the leading `fraction` (0..1) of `points` by arc length.
    private func trimFrontByArcFraction(_ fraction: Double) {
        guard fraction > 0, points.count >= 2 else { return }
        if fraction >= 1.0 {
            if let last = points.last { points = [last] }
            return
        }
        var total = 0.0
        for i in 1..<points.count { total += dist(points[i - 1].p, points[i].p) }
        guard total > 0.5 else { return }
        let target = total * fraction
        var acc = 0.0
        for i in 1..<points.count {
            let seg = dist(points[i - 1].p, points[i].p)
            if acc + seg >= target {
                let f = seg > 1e-6 ? (target - acc) / seg : 1.0
                let a = points[i - 1], b = points[i]
                let cut = Sample(p: mix(a.p, b.p, f), time: a.time + (b.time - a.time) * f)
                points = [cut] + Array(points[i...])
                return
            }
            acc += seg
        }
    }

    /// Returns the smoothed curve (tail -> head). Empty means the trail has expired.
    func curve(at now: Double, cursor: CGPoint) -> [CGPoint] {
        record(cursor, at: now)
        guard !points.isEmpty else { return [] }

        let idle = max(0, now - lastMove)
        if idle >= lifetime {
            reset()
            return []
        }

        // First trim samples older than `lifetime` smoothly by timestamp.
        let cutoff = now - lifetime
        var idx = 0
        while idx + 1 < points.count && points[idx + 1].time <= cutoff { idx += 1 }

        var raw: [CGPoint] = []
        raw.reserveCapacity(points.count + 2)
        if idx + 1 < points.count && points[idx].time < cutoff {
            let a = points[idx], b = points[idx + 1]
            let f = min(1.0, max(0.0, (cutoff - a.time) / max(1e-6, b.time - a.time)))
            raw.append(mix(a.p, b.p, f))
            for i in (idx + 1)..<points.count { raw.append(points[i].p) }
        } else {
            for i in idx..<points.count { raw.append(points[i].p) }
        }
        if let tail = raw.last, dist(tail, cursor) >= 0.25 {
            raw.append(cursor)
        }

        var smoothed = smooth(raw)
        // While stopped, retract uniformly along spatial arc length (not timestamp),
        // so a fast second swipe after a pause always shrinks smoothly and never freezes.
        if idle > 0.004 && smoothed.count >= 2 {
            smoothed = trimCurveByArcFraction(smoothed, fraction: min(1.0, idle / lifetime))
        }
        return smoothed
    }

    private func trimCurveByArcFraction(_ pts: [CGPoint], fraction: Double) -> [CGPoint] {
        guard fraction > 0, pts.count >= 2 else { return pts }
        if fraction >= 1.0 { return [pts[pts.count - 1]] }
        var total = 0.0
        for i in 1..<pts.count { total += dist(pts[i - 1], pts[i]) }
        guard total > 0.25 else { return [pts[pts.count - 1]] }
        let target = total * fraction
        var acc = 0.0
        for i in 1..<pts.count {
            let seg = dist(pts[i - 1], pts[i])
            if acc + seg >= target {
                let f = seg > 1e-6 ? (target - acc) / seg : 1.0
                return [mix(pts[i - 1], pts[i], f)] + Array(pts[i...])
            }
            acc += seg
        }
        return [pts[pts.count - 1]]
    }

    private func smooth(_ raw: [CGPoint]) -> [CGPoint] {
        guard raw.count >= 2 else { return raw }

        var ctrl: [CGPoint] = [raw[0]]
        ctrl.reserveCapacity(raw.count)
        for i in 1..<(raw.count - 1) where dist(ctrl[ctrl.count - 1], raw[i]) >= 2.2 {
            ctrl.append(raw[i])
        }
        let end = raw[raw.count - 1]
        if dist(ctrl[ctrl.count - 1], end) >= 0.25 {
            ctrl.append(end)
        } else if ctrl.count > 1 {
            ctrl[ctrl.count - 1] = end
        }
        guard ctrl.count >= 2 else { return ctrl }

        if ctrl.count == 2 {
            let steps = max(2, min(24, Int(ceil(dist(ctrl[0], ctrl[1]) / 2.5))))
            return (0...steps).map { mix(ctrl[0], ctrl[1], Double($0) / Double(steps)) }
        }

        // Light relaxation removes 1 px mouse quantization jitter (endpoints fixed).
        var pts = ctrl
        if pts.count >= 4 {
            for i in 1..<(pts.count - 1) {
                pts[i] = CGPoint(x: 0.2 * ctrl[i - 1].x + 0.6 * ctrl[i].x + 0.2 * ctrl[i + 1].x,
                                 y: 0.2 * ctrl[i - 1].y + 0.6 * ctrl[i].y + 0.2 * ctrl[i + 1].y)
            }
        }

        // Centripetal Catmull-Rom (alpha = 0.5): smooth, no cusps or overshoot.
        let n = pts.count
        let before = CGPoint(x: 2 * pts[0].x - pts[1].x, y: 2 * pts[0].y - pts[1].y)
        let after = CGPoint(x: 2 * pts[n - 1].x - pts[n - 2].x, y: 2 * pts[n - 1].y - pts[n - 2].y)

        var out: [CGPoint] = [pts[0]]
        out.reserveCapacity(n * 5)
        for i in 0..<(n - 1) {
            let p0 = i == 0 ? before : pts[i - 1]
            let p1 = pts[i], p2 = pts[i + 1]
            let p3 = i + 2 < n ? pts[i + 2] : after
            let segLen = dist(p1, p2)
            let steps = max(2, min(10, Int(ceil(segLen / 3.5))))
            let t1 = pow(max(1e-4, dist(p0, p1)), 0.5)
            let t2 = t1 + pow(max(1e-4, segLen), 0.5)
            let t3 = t2 + pow(max(1e-4, dist(p2, p3)), 0.5)
            for s in 1...steps {
                let t = t1 + (t2 - t1) * (Double(s) / Double(steps))
                let a1 = mix(p0, p1, t / t1)
                let a2 = mix(p1, p2, (t - t1) / (t2 - t1))
                let a3 = mix(p2, p3, (t - t2) / (t3 - t2))
                let b1 = mix(a1, a2, t / t2)
                let b2 = mix(a2, a3, (t - t1) / (t3 - t1))
                out.append(mix(b1, b2, (t - t1) / (t2 - t1)))
            }
        }
        return out
    }
}

// MARK: - Metal ribbon renderer

struct RibbonVertex {
    var pos: SIMD2<Float>
    var radial: SIMD2<Float>
    var colorU: SIMD4<Float>   // rgb + arc-length position u
}

struct RibbonUniforms {
    var viewSize: SIMD2<Float>
    var scale: Float
    var _pad: Float = 0
}

private let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct RibbonVertex { float2 pos; float2 radial; float4 colorU; };
struct RibbonUniforms { float2 viewSize; float scale; float _pad; };
struct VOut { float4 position [[position]]; float2 radial; float4 colorU; };

static inline float widthFactor(float u) {
    const float join = 0.20;
    if (u <= join) return 0.10 + 0.90 * pow(max(0.0, u), 0.72);
    const float a = 0.10 + 0.90 * pow(join, 0.72);
    const float slope = 0.90 * 0.72 * pow(join, -0.28);
    const float len = 1.0 - join;
    const float k = (slope * len / (0.46 - a) - 1.0) / len;
    float d = u - join;
    return a + slope * d / (1.0 + k * d);
}

vertex VOut trailVertex(const device RibbonVertex *v [[buffer(0)]],
                        constant RibbonUniforms &u [[buffer(1)]],
                        uint vid [[vertex_id]]) {
    VOut o;
    o.position = float4((v[vid].pos / max(u.viewSize, float2(1.0))) * 2.0 - 1.0, 0.0, 1.0);
    o.radial = v[vid].radial;
    o.colorU = v[vid].colorU;
    return o;
}

fragment float4 trailFragment(VOut in [[stage_in]], constant RibbonUniforms &uni [[buffer(0)]]) {
    float u = clamp(in.colorU.w, 0.0, 1.0);
    float d = length(in.radial);
    float aa = max(0.32, 0.75 / max(1.0, uni.scale));
    float fade = pow(u, 1.35);
    float wf = widthFactor(u);

    float rOuter = max(0.48, 12.0 * wf) * 0.5;
    float rInner = max(0.48, 6.24 * wf) * 0.5;
    float rCore  = max(0.48, 3.20 * wf) * 0.5;

    float cOuter = 1.0 - smoothstep(rOuter * 0.20, rOuter + aa, d);
    float cInner = 1.0 - smoothstep(rInner * 0.30, rInner + aa, d);
    float cCore  = 1.0 - smoothstep(max(0.0, rCore - aa), rCore + aa, d);

    float a1 = 0.11 * fade * cOuter;
    float a2 = 0.20 * fade * cInner;
    float a3 = 0.92 * fade * cCore;
    float alpha = 1.0 - (1.0 - a1) * (1.0 - a2) * (1.0 - a3);
    return float4(in.colorU.rgb * alpha, alpha);   // premultiplied
}
"""

final class TrailRenderer {
    static let shared = TrailRenderer()

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private var vertices: [RibbonVertex] = []
    private var arcScratch: [Double] = []
    private var dirScratch: [SIMD2<Double>] = []
    private var leftScratch: [RibbonVertex] = []
    private var rightScratch: [RibbonVertex] = []
    private var vertexBuffer: MTLBuffer?

    private init?() {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let q = dev.makeCommandQueue(),
              let lib = try? dev.makeLibrary(source: shaderSource, options: nil) else { return nil }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = lib.makeFunction(name: "trailVertex")
        desc.fragmentFunction = lib.makeFunction(name: "trailFragment")
        let att = desc.colorAttachments[0]!
        att.pixelFormat = .bgra8Unorm
        att.isBlendingEnabled = true
        att.sourceRGBBlendFactor = .one
        att.destinationRGBBlendFactor = .oneMinusSourceAlpha
        att.sourceAlphaBlendFactor = .one
        att.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let state = try? dev.makeRenderPipelineState(descriptor: desc) else { return nil }
        device = dev; queue = q; pipeline = state
    }

    /// Renders synchronously. GPU work for one trail is well under a millisecond,
    /// and waiting for completion guarantees the IOSurface is final before display.
    func render(_ curve: [CGPoint], palette: Palette, into texture: MTLTexture, viewSize: CGSize, scale: CGFloat) {
        autoreleasepool {
            buildVertices(curve, palette: palette)
            guard let cmd = queue.makeCommandBuffer() else { return }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }

            if !vertices.isEmpty {
                let bytes = vertices.count * MemoryLayout<RibbonVertex>.stride
                if (vertexBuffer?.length ?? 0) < bytes {
                    vertexBuffer = device.makeBuffer(length: max(bytes, 64 * 1024) * 2, options: .storageModeShared)
                }
                if let vb = vertexBuffer {
                    _ = vertices.withUnsafeBytes { memcpy(vb.contents(), $0.baseAddress!, bytes) }
                    var uni = RibbonUniforms(viewSize: SIMD2<Float>(Float(viewSize.width), Float(viewSize.height)),
                                             scale: Float(scale))
                    enc.setRenderPipelineState(pipeline)
                    enc.setVertexBuffer(vb, offset: 0, index: 0)
                    enc.setVertexBytes(&uni, length: MemoryLayout<RibbonUniforms>.stride, index: 1)
                    enc.setFragmentBytes(&uni, length: MemoryLayout<RibbonUniforms>.stride, index: 0)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertices.count)
                }
            }
            enc.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
        }
    }

    /// Triangle-strip ribbon with shared per-vertex miter normals (no overlaps,
    /// so no beads) plus a semicircular head cap.
    private func buildVertices(_ curve: [CGPoint], palette: Palette) {
        vertices.removeAll(keepingCapacity: true)
        let n = curve.count
        guard n >= 2 else { return }

        arcScratch.removeAll(keepingCapacity: true)
        arcScratch.reserveCapacity(n)
        arcScratch.append(0)
        for i in 1..<n { arcScratch.append(arcScratch[i - 1] + dist(curve[i - 1], curve[i])) }
        let total = arcScratch[n - 1]
        guard total > 0.2 else { return }

        dirScratch.removeAll(keepingCapacity: true)
        dirScratch.reserveCapacity(n - 1)
        var lastD = SIMD2<Double>(1, 0)
        for i in 0..<(n - 1) {
            let dx = Double(curve[i + 1].x - curve[i].x), dy = Double(curve[i + 1].y - curve[i].y)
            let l = hypot(dx, dy)
            if l > 1e-5 { lastD = SIMD2(dx / l, dy / l) }
            dirScratch.append(lastD)
        }

        leftScratch.removeAll(keepingCapacity: true)
        rightScratch.removeAll(keepingCapacity: true)
        leftScratch.reserveCapacity(n); rightScratch.reserveCapacity(n)
        for i in 0..<n {
            let u = arcScratch[i] / total
            let halfW = max(0.48, 12.0 * trailWidthFactor(u)) * 0.5 + 1.5
            let dP = dirScratch[max(0, i - 1)], dN = dirScratch[min(n - 2, i)]
            let nN = SIMD2<Double>(-dN.y, dN.x)
            var norm = SIMD2<Double>(-dP.y, dP.x) + nN
            let nl = hypot(norm.x, norm.y)
            var miter = 1.0
            if nl > 1e-4 {
                norm /= nl
                miter = min(1.15, 1.0 / max(0.5, norm.x * nN.x + norm.y * nN.y))
            } else {
                norm = nN
            }
            let off = halfW * miter
            let px = Double(curve[i].x), py = Double(curve[i].y)
            let c = palette.rgbAt(u)
            let cu = SIMD4<Float>(c.x, c.y, c.z, Float(u))
            leftScratch.append(RibbonVertex(pos: SIMD2(Float(px + norm.x * off), Float(py + norm.y * off)),
                                            radial: SIMD2(Float(halfW), 0), colorU: cu))
            rightScratch.append(RibbonVertex(pos: SIMD2(Float(px - norm.x * off), Float(py - norm.y * off)),
                                             radial: SIMD2(Float(-halfW), 0), colorU: cu))
        }

        vertices.reserveCapacity((n - 1) * 6 + 36)
        for i in 0..<(n - 1) {
            vertices.append(leftScratch[i]); vertices.append(rightScratch[i]); vertices.append(leftScratch[i + 1])
            vertices.append(leftScratch[i + 1]); vertices.append(rightScratch[i]); vertices.append(rightScratch[i + 1])
        }

        let tip = curve[n - 1]
        let tD = dirScratch[n - 2], tN = SIMD2<Double>(-tD.y, tD.x)
        let rCap = max(0.48, 12.0 * trailWidthFactor(1.0)) * 0.5 + 1.5
        let c = palette.rgbAt(1.0)
        let cu = SIMD4<Float>(c.x, c.y, c.z, 1.0)
        let center = RibbonVertex(pos: SIMD2(Float(tip.x), Float(tip.y)), radial: .zero, colorU: cu)
        func rim(_ a: Double) -> RibbonVertex {
            let v = tD * cos(a) + tN * sin(a)
            return RibbonVertex(pos: SIMD2(Float(Double(tip.x) + v.x * rCap), Float(Double(tip.y) + v.y * rCap)),
                                radial: SIMD2(Float(sin(a) * rCap), Float(cos(a) * rCap)), colorU: cu)
        }
        for s in 0..<12 {
            let a0 = -Double.pi / 2 + Double.pi * Double(s) / 12
            let a1 = -Double.pi / 2 + Double.pi * Double(s + 1) / 12
            vertices.append(center); vertices.append(rim(a0)); vertices.append(rim(a1))
        }
    }
}

// MARK: - IOSurface pool (our own buffers: never blocks)

final class SurfacePool {
    struct Slot {
        let surface: IOSurface
        let texture: MTLTexture
    }

    private(set) var pixelW = 0
    private(set) var pixelH = 0
    private var slots: [Slot] = []
    private var cursor = 0

    /// Makes sure every slot is at least w x h pixels. Grows in 256 px steps.
    func ensure(w: Int, h: Int, device: MTLDevice) -> Bool {
        if !slots.isEmpty && w <= pixelW && h <= pixelH { return true }
        func roundUp(_ v: Int) -> Int { max(512, (v + 255) / 256 * 256) }
        let nw = max(pixelW, roundUp(w)), nh = max(pixelH, roundUp(h))
        var fresh: [Slot] = []
        for _ in 0..<3 {
            guard let slot = Self.makeSlot(w: nw, h: nh, device: device) else { return false }
            fresh.append(slot)
        }
        slots = fresh
        pixelW = nw; pixelH = nh; cursor = 0
        return true
    }

    /// Next slot not currently held by the WindowServer.
    func nextSlot(device: MTLDevice) -> Slot? {
        for _ in 0..<slots.count {
            let s = slots[cursor]
            cursor = (cursor + 1) % slots.count
            if !s.surface.isInUse { return s }
        }
        // All busy (rare): add one more instead of waiting.
        guard slots.count < 6, let extra = Self.makeSlot(w: pixelW, h: pixelH, device: device) else {
            return slots.first
        }
        slots.append(extra)
        return extra
    }

    func releaseIfLarge() {
        if pixelW * pixelH > 512 * 512 {
            slots.removeAll(); pixelW = 0; pixelH = 0; cursor = 0
        }
    }

    private static func makeSlot(w: Int, h: Int, device: MTLDevice) -> Slot? {
        let align = device.minimumLinearTextureAlignment(for: .bgra8Unorm)
        let rowBytes = (w * 4 + align - 1) / align * align
        let props: [IOSurfacePropertyKey: Any] = [
            .width: w, .height: h, .bytesPerElement: 4, .bytesPerRow: rowBytes,
            .pixelFormat: UInt32(0x4247_5241) // 'BGRA'
        ]
        guard let surface = IOSurface(properties: props) else { return nil }
        if let cs = trailColorSpace.copyPropertyList() {
            IOSurfaceSetValue(surface, kIOSurfaceColorSpace, cs)
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = .renderTarget
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc, iosurface: surface, plane: 0) else { return nil }
        return Slot(surface: surface, texture: tex)
    }
}

// MARK: - Per-screen overlay

/// A static, full-screen, click-through window. Only the small trail layer inside it moves.
final class TrailOverlay {
    let window: NSWindow
    private let trailLayer = CALayer()
    private let scale: CGFloat
    private let pool = SurfacePool()
    private(set) var isShowing = false

    init(screen: NSScreen) {
        scale = screen.backingScaleFactor
        window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)))
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        window.hidesOnDeactivate = false
        window.isExcludedFromWindowsMenu = true

        // Layer-hosting view: we own the layer tree, AppKit never redraws it.
        let view = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        let root = CALayer()
        root.masksToBounds = true
        view.layer = root
        view.wantsLayer = true
        trailLayer.isHidden = true
        trailLayer.isOpaque = false
        trailLayer.contentsScale = scale
        trailLayer.anchorPoint = .zero
        trailLayer.actions = ["contents": NSNull(), "position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
        root.addSublayer(trailLayer)
        window.contentView = view
        window.setFrame(screen.frame, display: false)
    }

    func show(_ curve: [CGPoint], palette: Palette, renderer: TrailRenderer) {
        let frame = window.frame
        let visible = paddedBounds(curve).intersection(frame)
        guard !visible.isNull, visible.width >= 1, visible.height >= 1 else { hide(); return }

        // Pixel-aligned layer origin (global coordinates).
        let ox = floor(visible.minX * scale) / scale
        let oy = floor(visible.minY * scale) / scale
        let needW = Int(ceil((visible.maxX - ox) * scale))
        let needH = Int(ceil((visible.maxY - oy) * scale))
        guard pool.ensure(w: needW, h: needH, device: renderer.device),
              let slot = pool.nextSlot(device: renderer.device) else { return }

        let layerSize = CGSize(width: CGFloat(pool.pixelW) / scale, height: CGFloat(pool.pixelH) / scale)
        let local = curve.map { CGPoint(x: $0.x - ox, y: $0.y - oy) }
        renderer.render(local, palette: palette, into: slot.texture, viewSize: layerSize, scale: scale)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trailLayer.frame = CGRect(origin: CGPoint(x: ox - frame.minX, y: oy - frame.minY), size: layerSize)
        if (trailLayer.contents as AnyObject?) === (slot.surface as AnyObject) {
            StallLog.write("same IOSurface reused while displayed")
            trailLayer.contents = nil
        }
        trailLayer.contents = slot.surface
        trailLayer.isHidden = false
        CATransaction.commit()
        isShowing = true
    }

    func hide() {
        guard isShowing else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trailLayer.isHidden = true
        trailLayer.contents = nil
        CATransaction.commit()
        isShowing = false
        pool.releaseIfLarge()
    }

    func close() {
        window.orderOut(nil)
        window.close()
    }
}

// MARK: - Stall log (diagnostics)

enum StallLog {
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/FlowTrailV2.log")

    static func write(_ message: String) {
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 256 * 1024 {
            try? fm.removeItem(at: url)
        }
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(data)
            try? h.close()
        } else {
            try? data.write(to: url)
        }
    }
}

// MARK: - App controller

final class AppDelegate: NSObject, NSApplicationDelegate {
    let trail = Trail()
    let renderer = TrailRenderer.shared
    var overlays: [TrailOverlay] = []

    var frameTimer: DispatchSourceTimer?
    var wakeTimer: DispatchSourceTimer?
    var lastFrameTime: Double?
    var lastWakePoll: Double?
    var activityToken: NSObjectProtocol?
    var globalMonitor: Any?
    var localMonitor: Any?

    var lastCursor: CGPoint?
    var paused = false
    var sleeping = false
    var palette = min(palettes.count - 1, max(0, UserDefaults.standard.integer(forKey: "palette")))

    var status: NSStatusItem!
    var pauseItem: NSMenuItem!
    var colorItems: [NSMenuItem] = []

    var isAnimating: Bool { frameTimer != nil }
    var isActive: Bool { !paused && !sleeping }

    // MARK: Launch

    func applicationDidFinishLaunching(_ notification: Notification) {
        let bundleID = Bundle.main.bundleIdentifier ?? "local.flowtrail.v2"
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).count > 1 {
            NSApp.terminate(nil); return
        }
        buildMenu()
        updateActivityToken()
        rebuildScreens()

        NotificationCenter.default.addObserver(self, selector: #selector(rebuildScreens),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            ws.addObserver(self, selector: #selector(suspend), name: name, object: nil)
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            ws.addObserver(self, selector: #selector(resume), name: name, object: nil)
        }

        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        lastCursor = NSEvent.mouseLocation
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in self?.handleMouse() }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] e in self?.handleMouse(); return e }
    }

    private func buildMenu() {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "cursorarrow.rays", accessibilityDescription: "FlowTrail v2")
        status.button?.toolTip = "FlowTrail v2 连续丝滑拖尾"

        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "FlowTrail v2", action: nil, keyEquivalent: ""))
        menu.addItem(.separator())
        pauseItem = NSMenuItem(title: "暂停 / Pause", action: #selector(togglePause), keyEquivalent: "")
        pauseItem.target = self
        menu.addItem(pauseItem)

        let colors = NSMenu()
        for (i, p) in palettes.enumerated() {
            let item = NSMenuItem(title: p.name, action: #selector(changePalette(_:)), keyEquivalent: "")
            item.target = self; item.tag = i; item.state = (i == palette ? .on : .off)
            colors.addItem(item); colorItems.append(item)
        }
        let colorMenu = NSMenuItem(title: "配色", action: nil, keyEquivalent: "")
        colorMenu.submenu = colors
        menu.addItem(colorMenu)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出 / Quit", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        status.menu = menu
    }

    func updateActivityToken() {
        // NSAppSleepDisabled in Info.plist keeps global mouse monitors responsive while idle
        // without pinning the process to Performance cores via .latencyCritical.
        if isActive && isAnimating {
            if activityToken == nil {
                activityToken = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiatedAllowingIdleSystemSleep],
                    reason: "Animate cursor trail")
            }
        } else if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
    }

    // MARK: Input

    func handleMouse() {
        let loc = NSEvent.mouseLocation
        let prev = lastCursor
        if let prev, dist(prev, loc) < 1.0 { return }
        lastCursor = loc
        guard isActive else { return }

        let now = ProcessInfo.processInfo.systemUptime
        if isAnimating {
            trail.record(loc, at: now)
        } else {
            trail.begin(from: prev, to: loc, at: now)
            startAnimation()
            tick()
        }
    }

    // MARK: Frame loop

    func startAnimation() {
        guard !isAnimating, isActive else { return }
        stopWakeTimer()
        lastFrameTime = nil
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + .microseconds(16_667), repeating: .microseconds(16_667), leeway: .milliseconds(2))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        frameTimer = t
        updateActivityToken()
    }

    func stopAnimation() {
        frameTimer?.cancel()
        frameTimer = nil
        trail.reset()
        overlays.forEach { $0.hide() }
        lastCursor = NSEvent.mouseLocation
        updateActivityToken()
        if isActive { startWakeTimer() } else { stopWakeTimer() }
    }

    func tick() {
        let start = ProcessInfo.processInfo.systemUptime
        if let last = lastFrameTime, start - last > 0.1 {
            StallLog.write(String(format: "frame gap %.0f ms", (start - last) * 1000))
        }
        lastFrameTime = start

        let curve = trail.curve(at: start, cursor: NSEvent.mouseLocation)
        if curve.isEmpty { stopAnimation(); return }

        if curve.count >= 2, let renderer {
            let pal = palettes[palette]
            for o in overlays { o.show(curve, palette: pal, renderer: renderer) }
        } else {
            overlays.forEach { $0.hide() }
        }

        let cost = ProcessInfo.processInfo.systemUptime - start
        if cost > 0.03 {
            StallLog.write(String(format: "slow frame %.1f ms (%d curve points)", cost * 1000, curve.count))
        }
    }

    // MARK: Wake polling (low-power coalesced fallback when global monitor misses events)

    func startWakeTimer() {
        guard wakeTimer == nil, !isAnimating, isActive else { return }
        lastWakePoll = nil
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250), leeway: .milliseconds(60))
        t.setEventHandler { [weak self] in
            guard let self, !self.isAnimating else { return }
            self.handleMouse()
        }
        t.resume()
        wakeTimer = t
    }

    func stopWakeTimer() {
        wakeTimer?.cancel()
        wakeTimer = nil
    }

    // MARK: Screens & state

    @objc func rebuildScreens() {
        stopAnimation()
        overlays.forEach { $0.close() }
        overlays = NSScreen.screens.map { TrailOverlay(screen: $0) }
        if isActive { overlays.forEach { $0.window.orderFrontRegardless() } }
    }

    @objc func suspend() {
        sleeping = true
        updateActivityToken()
        stopAnimation()
        overlays.forEach { $0.window.orderOut(nil) }
    }

    @objc func resume() {
        sleeping = false
        updateActivityToken()
        if isActive { overlays.forEach { $0.window.orderFrontRegardless() } }
        stopAnimation()
    }

    @objc func togglePause() {
        paused.toggle()
        updateActivityToken()
        stopAnimation()
        overlays.forEach { paused ? $0.window.orderOut(nil) : $0.window.orderFrontRegardless() }
        pauseItem.title = paused ? "继续 / Resume" : "暂停 / Pause"
        status.button?.appearsDisabled = paused
    }

    @objc func changePalette(_ sender: NSMenuItem) {
        palette = sender.tag
        UserDefaults.standard.set(palette, forKey: "palette")
        colorItems.forEach { $0.state = ($0.tag == palette ? .on : .off) }
    }

    @objc func quitApp() { NSApp.terminate(nil) }

    func applicationWillTerminate(_ notification: Notification) {
        frameTimer?.cancel()
        stopWakeTimer()
        overlays.forEach { $0.close() }
        if let token = activityToken { ProcessInfo.processInfo.endActivity(token) }
        if let m = globalMonitor { NSEvent.removeMonitor(m) }
        if let m = localMonitor { NSEvent.removeMonitor(m) }
    }
}

// MARK: - Tests & benchmark

func check(_ ok: Bool, _ msg: String) {
    if !ok { fputs("FAIL: \(msg)\n", stderr); exit(1) }
}

func selfTest() {
    let t = Trail()
    check(t.curve(at: 1.0, cursor: .zero).count == 1, "initial sample")
    let full = t.curve(at: 1.016, cursor: CGPoint(x: 140, y: 80))
    check(full.count >= 20 && dist(full.last!, CGPoint(x: 140, y: 80)) < 0.01, "smooth curve ends at cursor")
    let mid = t.curve(at: 1.296, cursor: CGPoint(x: 140, y: 80))
    check(mid.count >= 2 && mid.count < full.count, "tail contracts")
    for dt in [0.555, 0.558, 0.5595, 0.5599, 0.55999] {
        _ = t.curve(at: 1.016 + dt, cursor: CGPoint(x: 140, y: 80))   // sub-pixel tail must not crash
    }
    check(t.curve(at: 1.60, cursor: CGPoint(x: 140, y: 80)).isEmpty, "expiry")

    t.begin(from: .zero, to: CGPoint(x: 400, y: 0), at: 5.0)
    let wake = t.curve(at: 5.0, cursor: CGPoint(x: 400, y: 0))
    check(dist(wake.first!, wake.last!) <= 26.0, "large wake jump is capped")

    // Regression: 1st move -> 0.45s pause -> 2nd fast 800pt swipe in 30ms -> stop.
    // Spatial arc-length retraction must shrink smoothly (~50% at halfway), never freeze.
    t.reset()
    _ = t.curve(at: 20.00, cursor: CGPoint(x: 100, y: 100))
    _ = t.curve(at: 20.02, cursor: CGPoint(x: 120, y: 100))
    _ = t.curve(at: 20.47, cursor: CGPoint(x: 130, y: 100))
    _ = t.curve(at: 20.48, cursor: CGPoint(x: 450, y: 100))
    let swipe2 = t.curve(at: 20.50, cursor: CGPoint(x: 920, y: 100))
    let swipe2Len = dist(swipe2.first!, swipe2.last!)
    let halfRetract = t.curve(at: 20.50 + 0.28, cursor: CGPoint(x: 920, y: 100))
    let halfLen = dist(halfRetract.first!, halfRetract.last!)
    check(halfLen < swipe2Len * 0.65 && halfLen > swipe2Len * 0.35,
          "2nd fast swipe retracts smoothly by arc length (full=\(swipe2Len), half=\(halfLen))")

    for i in 1...400 {
        _ = t.curve(at: 10.0 + Double(i) * 0.008, cursor: CGPoint(x: Double(i) * 40, y: Double(i % 2) * 80))
    }
    check(t.points.count <= t.maxSamples, "sample cap")

    // Render into an IOSurface and read pixels back.
    guard let r = TrailRenderer.shared else { check(false, "Metal unavailable"); return }
    let pool = SurfacePool()
    check(pool.ensure(w: 600, h: 300, device: r.device), "IOSurface pool allocation")
    guard let slot = pool.nextSlot(device: r.device) else { check(false, "IOSurface slot"); return }
    let curve = (0..<120).map { CGPoint(x: 20 + Double($0) * 3, y: 120 + 40 * sin(Double($0) * 0.08)) }
    r.render(curve, palette: palettes[0], into: slot.texture,
             viewSize: CGSize(width: CGFloat(pool.pixelW) / 2, height: CGFloat(pool.pixelH) / 2), scale: 2)
    let s = slot.surface
    s.lock(options: .readOnly, seed: nil)
    let base = s.baseAddress.assumingMemoryBound(to: UInt8.self)
    var maxAlpha: UInt8 = 0
    for y in stride(from: 0, to: s.height, by: 1) {
        let row = base + y * s.bytesPerRow
        for x in 0..<s.width { maxAlpha = max(maxAlpha, row[x * 4 + 3]) }
    }
    s.unlock(options: .readOnly, seed: nil)
    check(maxAlpha > 200, "IOSurface contains rendered trail (max alpha \(maxAlpha))")
    print("PASS: self-test")
}

func lifecycleTest() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let c = AppDelegate()
    c.updateActivityToken()
    c.rebuildScreens()
    c.stopAnimation()
    check(c.activityToken == nil && !c.isAnimating && c.wakeTimer != nil, "idle state releases activity token")

    // Several fast gestures back to back: every frame must stay fast.
    let base = NSEvent.mouseLocation
    var worst = 0.0
    for cycle in 0..<5 {
        c.lastCursor = CGPoint(x: base.x - 10, y: base.y)
        c.handleMouse()
        check(c.isAnimating && c.activityToken != nil && c.wakeTimer == nil, "gesture \(cycle) starts animation")
        for step in 1...30 {
            let now = ProcessInfo.processInfo.systemUptime
            let angle = Double(step) * 0.35
            c.trail.record(CGPoint(x: base.x + 300 * cos(angle) * Double(step) / 30,
                                   y: base.y + 200 * sin(angle) * Double(step) / 30), at: now)
            let t0 = ProcessInfo.processInfo.systemUptime
            c.tick()
            worst = max(worst, ProcessInfo.processInfo.systemUptime - t0)
        }
        c.stopAnimation()
        check(!c.isAnimating && c.activityToken == nil && c.wakeTimer != nil && c.overlays.allSatisfy { !$0.isShowing }, "gesture \(cycle) ends cleanly")
    }
    check(worst < 0.05, String(format: "worst frame %.1f ms", worst * 1000))

    c.suspend()
    check(c.activityToken == nil && c.wakeTimer == nil && c.overlays.allSatisfy { !$0.window.isVisible }, "suspend")
    c.resume()
    check(c.activityToken == nil && c.wakeTimer != nil, "resume stays low-power until mouse moves")
    c.suspend()
    print(String(format: "PASS: lifecycle (5 fast gestures, worst frame %.2f ms)", worst * 1000))
}

func benchmark() {
    guard let r = TrailRenderer.shared else { return }
    let pool = SurfacePool()
    _ = pool.ensure(w: 2000, h: 600, device: r.device)
    let curve = (0..<360).map { CGPoint(x: Double($0) * 2.4 + 30, y: 150 + 70 * sin(Double($0) * 0.02)) }
    let size = CGSize(width: CGFloat(pool.pixelW) / 2, height: CGFloat(pool.pixelH) / 2)
    let t0 = ProcessInfo.processInfo.systemUptime
    for _ in 0..<300 {
        if let slot = pool.nextSlot(device: r.device) {
            r.render(curve, palette: palettes[6], into: slot.texture, viewSize: size, scale: 2)
        }
    }
    print(String(format: "300 frames: %.3f s (%.2f ms/frame)", ProcessInfo.processInfo.systemUptime - t0,
                 (ProcessInfo.processInfo.systemUptime - t0) / 300 * 1000))
}

// MARK: - Entry

let args = CommandLine.arguments
if args.contains("--self-test") {
    selfTest()
} else if args.contains("--power-test") {
    lifecycleTest()
} else if args.contains("--benchmark") {
    benchmark()
} else {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
