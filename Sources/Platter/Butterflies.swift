import AppKit
import simd

/// One corner of a butterfly triangle: a homogeneous image point (u·w, v·w, w with u, v in 0…1),
/// texture coordinates (s, t, layer) and a premultiplied tint. Matches `SV` in the shader.
struct SpriteVertex {
    var pos: SIMD3<Float>
    var uv: SIMD3<Float>
    var tint: SIMD4<Float>
}

/// Butterflies for the garden room. They live in the room's own 3D space (metres, the same world the
/// photo was rendered in), come in through the open casement, wander, and land on the flowers, the
/// lamp, the turntable and the records. Each wing is a quad projected through the real camera, so
/// they have the right size and perspective everywhere, and zoom with the room.
/// At night they rest with their wings folded; the cursor (or the tonearm) startles them.
@MainActor
final class ButterflyFlock {
    struct Perch { let key: String; let p: SIMD3<Double> }

    /// Is the flock in this room (and switched on)?
    private(set) var active = false
    /// Perch groups that exist right now (e.g. "tt_vintage", "vase_rose", "bear").
    var activeKeys: Set<String> = [] { didSet { if activeKeys != oldValue { dropInvalidPerches() } } }
    /// "night" | "golden" | "day", and whether the lamp is on.
    var mode = "day"
    var lampOn = true

    private var P: [SIMD4<Double>] = []        // world -> (u·w, v·w, w), u and v normalised
    private var perches: [Perch] = []
    private var entryOut = SIMD3<Double>(0, 0, 0), entryIn = SIMD3<Double>(0, 0, 0)
    private var flies: [Fly] = []
    private var last = Date()

    private enum State {
        case away(until: Date)
        case entering(stage: Int)
        case flying(perch: Int)
        case landed(perch: Int, until: Date, nextFlick: Date)
        case leaving(stage: Int)
    }

    private final class Fly {
        let species: Int
        let span: Double
        var pos = SIMD3<Double>(0, 0, 0)
        var vel = SIMD3<Double>(0, 0, 0)
        var wander = SIMD3<Double>(0, 0, 0)
        var yaw = 0.0
        var pitch = 0.0
        var phase = Double.random(in: 0..<6)
        var angle = 60.0                       // wing angle, degrees: 0 flat open, 90 folded up
        var flickUntil = Date.distantPast
        var state: State
        init(species: Int, span: Double, state: State) { self.species = species; self.span = span; self.state = state }
    }

    // MARK: Scene

    func setScene(assets: PlateAssets, room: RoomStyle, enabled: Bool) {
        let m = assets.meta
        guard enabled, room.butterflies, let g = m.geometry, g.P.count == 3, let perch = g.perches, let entry = perch["entry"]?.first
        else { active = false; flies = []; return }
        let w = Double(m.width), h = Double(m.height)
        P = [SIMD4(g.P[0].map { $0 / w }), SIMD4(g.P[1].map { $0 / h }), SIMD4(g.P[2].map { $0 })].map { SIMD4($0[0], $0[1], $0[2], $0[3]) }
        perches = perch.filter { $0.key != "entry" }.flatMap { k, pts in pts.map { Perch(key: k, p: SIMD3($0[0], $0[1], $0[2])) } }
        entryOut = SIMD3(entry[0], entry[1] + 0.35, entry[2] + 0.05)
        entryIn = SIMD3(entry[0], entry[1] - 0.25, entry[2] + 0.04)
        let wasActive = active
        active = true
        if !wasActive || flies.isEmpty { populate() }
    }

    func setEnabled(_ on: Bool) {
        if !on { active = false; flies = [] }
    }

    private func populate() {
        let now = Date()
        flies = [
            Fly(species: 0, span: 0.082, state: .away(until: now)),
            Fly(species: 1, span: 0.058, state: .away(until: now.addingTimeInterval(.random(in: 8...20)))),
            Fly(species: 2, span: 0.066, state: .away(until: now.addingTimeInterval(.random(in: 30...70)))),
        ]
        // The first one is already here, sitting on something.
        if let i = pickPerch(excluding: nil) {
            let f = flies[0]
            f.pos = perches[i].p
            f.yaw = .random(in: -1...1)
            f.angle = 20
            f.state = .landed(perch: i, until: now.addingTimeInterval(.random(in: 4...10)), nextFlick: now.addingTimeInterval(2))
        }
        last = now
    }

    private var isNight: Bool { mode == "night" }

    private func usable(_ i: Int) -> Bool {
        let k = perches[i].key
        return activeKeys.contains(k)
    }

    private func occupied(_ i: Int) -> Bool {
        flies.contains {
            switch $0.state {
            case .landed(let p, _, _), .flying(let p): return p == i
            default: return false
            }
        }
    }

    private func pickPerch(excluding: Int?) -> Int? {
        let weights: [String: Double] = ["lamp": 1, "stack": 0.8, "stand": 1, "shelf": 0.6, "bear": 1.4]
        var choices: [(Int, Double)] = []
        for i in perches.indices where i != excluding && usable(i) && !occupied(i) {
            let k = perches[i].key
            let w = k.hasPrefix("vase_") ? 2.2 : k.hasPrefix("tt_") ? 1.2 : weights[k] ?? 1
            choices.append((i, w))
        }
        let total = choices.reduce(0) { $0 + $1.1 }
        guard total > 0 else { return nil }
        var r = Double.random(in: 0..<total)
        for (i, w) in choices { r -= w; if r <= 0 { return i } }
        return choices.last?.0
    }

    private func dropInvalidPerches() {
        for f in flies {
            if case .landed(let p, _, _) = f.state, p < perches.count, !usable(p) { takeOff(f, from: p) }
            if case .flying(let p) = f.state, p < perches.count, !usable(p) {
                if let n = pickPerch(excluding: p) { f.state = .flying(perch: n) } else { f.state = .leaving(stage: 0) }
            }
        }
    }

    private func takeOff(_ f: Fly, from p: Int?) {
        f.vel = SIMD3(.random(in: -0.1...0.1), .random(in: -0.15...0), 0.22)
        if !isNight, Double.random(in: 0..<1) < 0.22 || perches.isEmpty {
            f.state = .leaving(stage: 0)
        } else if let n = pickPerch(excluding: p) {
            f.state = .flying(perch: n)
        } else {
            f.state = .leaving(stage: 0)
        }
    }

    /// For stills: one on the flowers, one on the turntable, one in the air between them.
    func poseForSnapshot() {
        guard active else { return }
        let far = Date().addingTimeInterval(1e6)
        var used: [Int] = []
        for (f, prefixes) in zip(flies, [["vase_", "lamp"], ["tt_", "stack"]]) {
            guard let i = prefixes.lazy.compactMap({ p in self.perches.indices.first { self.usable($0) && self.perches[$0].key.hasPrefix(p) } }).first
            else { continue }
            used.append(i)
            f.pos = perches[i].p
            f.yaw = used.count == 1 ? 0.6 : -0.9
            f.angle = isNight ? 86 : (used.count == 1 ? 32 : 55)
            f.state = .landed(perch: i, until: far, nextFlick: far)
        }
        if flies.count > 2, used.count == 2 {
            let f = flies[2]
            f.pos = (perches[used[0]].p + perches[used[1]].p) / 2 + SIMD3(0, -0.12, 0.2)
            f.yaw = 1.2
            f.pitch = 0.35
            f.angle = 35
            f.state = .flying(perch: used[1])
        }
    }

    var debugDescription: String {
        flies.map { f in
            let q = project(f.pos)
            return "species \(f.species) state \(f.state) pos \(f.pos) uv \(q.map { "\($0)" } ?? "-")"
        }.joined(separator: "\n") + "\nperches \(perches.map { "\($0.key) usable \(activeKeys.contains($0.key))" })"
    }

    // MARK: Interaction

    /// Startles butterflies sitting near a point of the image (uv 0…1).
    func scare(near uv: SIMD2<Double>, radius: Double = 0.03) {
        guard active else { return }
        for f in flies {
            guard case .landed(let p, _, _) = f.state, let q = project(f.pos) else { continue }
            if simd_length(SIMD2(q.x, q.y) - uv) < radius { takeOff(f, from: p) }
        }
    }

    /// Startles butterflies sitting on a perch group (e.g. the turntable when its arm moves).
    func scare(prefix: String) {
        guard active else { return }
        for f in flies {
            if case .landed(let p, _, _) = f.state, perches[p].key.hasPrefix(prefix) { takeOff(f, from: p) }
        }
    }

    /// Something is in flight (or about to be): keep drawing frames.
    var isMoving: Bool {
        guard active else { return false }
        let now = Date()
        return flies.contains { f in
            switch f.state {
            case .away(let until): return now >= until && !isNight
            case .landed(_, let until, let flick): return now < f.flickUntil || (!isNight && (now >= until || now >= flick))
            default: return true
            }
        }
    }

    // MARK: Simulation

    func step() {
        guard active else { return }
        let now = Date()
        let dt = min(0.05, max(0, now.timeIntervalSince(last)))
        last = now
        for f in flies { step(f, dt: dt, now: now) }
    }

    private func step(_ f: Fly, dt: Double, now: Date) {
        switch f.state {
        case .away(let until):
            guard now >= until, !isNight else { return }
            f.pos = entryOut
            f.vel = SIMD3(0, -0.2, 0)
            f.state = .entering(stage: 0)
        case .entering(let stage):
            if fly(f, to: stage == 0 ? entryIn : entryIn + SIMD3(0, -0.15, 0.05), dt: dt, slow: false) {
                if stage == 0 { f.state = .entering(stage: 1) }
                else if let n = pickPerch(excluding: nil) { f.state = .flying(perch: n) }
                else { f.state = .leaving(stage: 0) }
            }
        case .leaving(let stage):
            if fly(f, to: stage == 0 ? entryIn : entryOut, dt: dt, slow: false) {
                if stage == 0 { f.state = .leaving(stage: 1) }
                else { f.state = .away(until: now.addingTimeInterval(.random(in: 18...60))) }
            }
        case .flying(let p):
            let target = perches[p].p
            // Come in from a little above, then settle.
            let d = simd_length(SIMD2(f.pos.x - target.x, f.pos.y - target.y))
            let aim = d > 0.06 ? target + SIMD3(0, 0, 0.05) : target
            if fly(f, to: aim, dt: dt, slow: d < 0.08), d < 0.01 {
                f.pos = target
                f.vel = .zero
                f.pitch = 0
                let stay = isNight ? 1e9 : Double.random(in: 7...18)
                f.state = .landed(perch: p, until: now.addingTimeInterval(stay), nextFlick: now.addingTimeInterval(.random(in: 1.5...4)))
            }
        case .landed(let p, var until, let flick):
            if !isNight, until.timeIntervalSince(now) > 120 {        // slept through the night: morning
                until = now.addingTimeInterval(.random(in: 4...15))
                f.state = .landed(perch: p, until: until, nextFlick: flick)
            }
            f.flickUntil = max(f.flickUntil, now >= flick && !isNight ? now.addingTimeInterval(.random(in: 0.6...1.4)) : f.flickUntil)
            if now >= flick, !isNight {
                f.state = .landed(perch: p, until: until, nextFlick: now.addingTimeInterval(.random(in: 5...12)))
            }
            // Basking with wings open; now and then they fold and open again. Folded up at night.
            let target: Double
            if isNight { target = 86 } else if now < f.flickUntil {
                f.phase += dt * 2 * .pi * 1.6
                target = 25 + 50 * (0.5 - 0.5 * cos(f.phase))
            } else { target = 32 }
            f.angle += (target - f.angle) * min(1, dt * 8)
            if now >= until, !isNight { takeOff(f, from: p) }
            return
        }
        // Wing beats in flight
        f.phase += dt * 2 * .pi * 9
        f.angle = 50 + 34 * sin(f.phase)
    }

    /// Steers toward a point with a butterfly's wandering, bobbing flight. True when it's there.
    @discardableResult
    private func fly(_ f: Fly, to target: SIMD3<Double>, dt: Double, slow: Bool) -> Bool {
        let d = target - f.pos
        let dist = simd_length(d)
        if dist < 0.012 { return true }
        let cruise = slow ? max(0.06, dist * 2.2) : 0.32
        var desired = d / dist * min(cruise, dist * 3 + 0.04)
        // Wander, less of it close to the target
        let r = SIMD3<Double>(.random(in: -1...1), .random(in: -1...1), .random(in: -1...1))
        f.wander = f.wander * (1 - dt * 1.2) + r * dt * 1.6
        if simd_length(f.wander) > 0.22 { f.wander = simd_normalize(f.wander) * 0.22 }
        desired += f.wander * min(1, dist / 0.2)
        // Stay above the cabinet top and out of the walls until it's time to land
        if f.pos.z < 0.74, dist > 0.08 { desired.z += 0.15 }
        f.vel += (desired - f.vel) * min(1, dt * 4)
        f.pos += f.vel * dt
        f.pos.z += sin(f.phase) * 0.012 * dt * 9         // bob with the wing beats
        let speed = simd_length(SIMD2(f.vel.x, f.vel.y))
        if speed > 0.02 {
            let want = atan2(-f.vel.x, f.vel.y)
            var dy = want - f.yaw
            while dy > .pi { dy -= 2 * .pi }
            while dy < -.pi { dy += 2 * .pi }
            f.yaw += dy * min(1, dt * 6)
        }
        f.pitch = 0.35
        return dist < 0.012
    }

    // MARK: Drawing

    private func project(_ p: SIMD3<Double>) -> SIMD3<Double>? {
        guard P.count == 3 else { return nil }
        let v = SIMD4(p, 1)
        let w = dot(P[2], v)
        guard w > 0.01 else { return nil }
        return SIMD3(dot(P[0], v) / w, dot(P[1], v) / w, w)
    }

    private func hom(_ p: SIMD3<Double>) -> SIMD3<Float> {
        let v = SIMD4(p, 1)
        return SIMD3(Float(dot(P[0], v)), Float(dot(P[1], v)), Float(dot(P[2], v)))
    }

    private var tint: SIMD3<Float> {
        switch mode {
        case "night": return lampOn ? SIMD3(0.34, 0.27, 0.21) : SIMD3(0.09, 0.11, 0.16)
        case "golden": return SIMD3(1.0, 0.8, 0.58)
        default: return SIMD3(0.93, 0.93, 0.92)
        }
    }

    /// Triangles for everything in view this frame.
    func vertices() -> [SpriteVertex] {
        guard active, P.count == 3 else { return [] }
        var out: [SpriteVertex] = []
        let t = tint
        for f in flies {
            if case .away = f.state { continue }
            let s = f.span
            let cy = cos(f.yaw), sy = sin(f.yaw), cp = cos(f.pitch), sp = sin(f.pitch)
            func world(_ l: SIMD3<Double>) -> SIMD3<Double> {
                // pitch about local x, then yaw about z
                let a = SIMD3(l.x, l.y * cp - l.z * sp, l.y * sp + l.z * cp)
                return f.pos + SIMD3(a.x * cy - a.y * sy, a.x * sy + a.y * cy, a.z)
            }
            func quad(_ c: [SIMD3<Double>], layer: Float, alpha: Float, tint tt: SIMD3<Float>) {
                // c: head-root, head-tip, tail-root, tail-tip (as s,t = 0,0 1,0 0,1 1,1)
                let st: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(1, 0), SIMD2(0, 1), SIMD2(1, 1)]
                for k in [0, 1, 2, 2, 1, 3] {
                    let uvs = st[k]
                    out.append(SpriteVertex(pos: hom(c[k]), uv: SIMD3(uvs.x, uvs.y, layer),
                                            tint: SIMD4(tt * alpha, alpha)))
                }
            }
            // Shadow on the surface it sits on
            if case .landed(let p, _, _) = f.state, !isNight {
                let z = perches[p].p.z + 0.001
                let c = SIMD3(f.pos.x + 0.004, f.pos.y + 0.006, z)
                let hx = s * 0.45, hy = s * 0.35
                quad([c + SIMD3(-hx, hy, 0), c + SIMD3(hx, hy, 0), c + SIMD3(-hx, -hy, 0), c + SIMD3(hx, -hy, 0)],
                     layer: 4, alpha: mode == "golden" ? 0.3 : 0.42, tint: .zero)
            }
            let a = f.angle * .pi / 180
            let ca = cos(a), sa = sin(a)
            let head = s * 0.46, tail = -s * 0.44, root = s * 0.012, tip = s * 0.5
            // Body (flat, under the wings), then the wings
            let bw = s * 0.09
            quad([world(SIMD3(-bw, s * 0.36, 0.002)), world(SIMD3(bw, s * 0.36, 0.002)),
                  world(SIMD3(-bw, -s * 0.3, 0.002)), world(SIMD3(bw, -s * 0.3, 0.002))],
                 layer: 3, alpha: 1, tint: t)
            for side in [-1.0, 1.0] {
                let r0 = SIMD3(side * root * ca, 0, root * sa)
                let r1 = SIMD3(side * tip * ca, 0, tip * sa)
                quad([world(r0 + SIMD3(0, head, 0.003)), world(r1 + SIMD3(0, head, 0.003)),
                      world(r0 + SIMD3(0, tail, 0.003)), world(r1 + SIMD3(0, tail, 0.003))],
                     layer: Float(f.species), alpha: 1, tint: t * (side < 0 ? 0.94 : 1))
            }
        }
        return out
    }

    // MARK: Art

    static let artSize = 256

    /// Wing art for three species (right wings; the left ones are the same, mirrored), a body, and a soft
    /// shadow: premultiplied RGBA8, sRGB, `artSize` square each.
    static func art() -> [Data] {
        [wing(species: 0), wing(species: 1), wing(species: 2), body(), shadow()]
    }

    private static func context() -> CGContext {
        let n = artSize
        let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // Draw with y down (t = 0 at the head end), x = 0 at the body.
        ctx.translateBy(x: 0, y: CGFloat(n))
        ctx.scaleBy(x: CGFloat(n), y: -CGFloat(n))
        ctx.setShouldAntialias(true)
        return ctx
    }

    private static func data(_ ctx: CGContext) -> Data {
        Data(bytes: ctx.data!, count: artSize * artSize * 4)
    }

    private static func c(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
        CGColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    private static func forewing() -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0.02, y: 0.36))
        p.addCurve(to: CGPoint(x: 0.95, y: 0.05), control1: CGPoint(x: 0.22, y: 0.1), control2: CGPoint(x: 0.66, y: 0.02))
        p.addCurve(to: CGPoint(x: 0.78, y: 0.5), control1: CGPoint(x: 1.0, y: 0.2), control2: CGPoint(x: 0.92, y: 0.4))
        p.addCurve(to: CGPoint(x: 0.03, y: 0.5), control1: CGPoint(x: 0.55, y: 0.58), control2: CGPoint(x: 0.25, y: 0.52))
        p.closeSubpath()
        return p
    }

    private static func hindwing() -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0.03, y: 0.47))
        p.addCurve(to: CGPoint(x: 0.7, y: 0.56), control1: CGPoint(x: 0.3, y: 0.42), control2: CGPoint(x: 0.6, y: 0.46))
        p.addCurve(to: CGPoint(x: 0.5, y: 0.95), control1: CGPoint(x: 0.8, y: 0.7), control2: CGPoint(x: 0.7, y: 0.92))
        p.addCurve(to: CGPoint(x: 0.04, y: 0.62), control1: CGPoint(x: 0.3, y: 0.98), control2: CGPoint(x: 0.1, y: 0.82))
        p.closeSubpath()
        return p
    }

    /// Veins: from the wing root out to the margin.
    private static func veins(_ ctx: CGContext, color: CGColor, width: CGFloat) {
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        let fore: [CGPoint] = [CGPoint(x: 0.9, y: 0.08), CGPoint(x: 0.95, y: 0.2), CGPoint(x: 0.9, y: 0.34), CGPoint(x: 0.8, y: 0.46), CGPoint(x: 0.6, y: 0.53)]
        for e in fore {
            ctx.move(to: CGPoint(x: 0.05, y: 0.4))
            ctx.addQuadCurve(to: e, control: CGPoint(x: (0.05 + e.x) / 2, y: min(0.4, e.y) - 0.05))
        }
        let hind: [CGPoint] = [CGPoint(x: 0.68, y: 0.6), CGPoint(x: 0.66, y: 0.76), CGPoint(x: 0.52, y: 0.9), CGPoint(x: 0.3, y: 0.92)]
        for e in hind {
            ctx.move(to: CGPoint(x: 0.05, y: 0.52))
            ctx.addQuadCurve(to: e, control: CGPoint(x: (0.05 + e.x) / 2, y: (0.52 + e.y) / 2 - 0.03))
        }
        ctx.strokePath()
    }

    private static func gradientFill(_ ctx: CGContext, _ path: CGPath, inner: CGColor, outer: CGColor) {
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [inner, outer] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(g, startCenter: CGPoint(x: 0.0, y: 0.48), startRadius: 0, endCenter: CGPoint(x: 0.0, y: 0.48),
                               endRadius: 0.95, options: [.drawsAfterEndLocation])
        ctx.restoreGState()
    }

    private static func dots(_ ctx: CGContext, along path: CGPath, inset: CGFloat, color: CGColor, radius: CGFloat, count: Int,
                             tRange: ClosedRange<CGFloat>) {
        // Dots spaced along the outer margin (sampled from the path's flattened points).
        var pts: [CGPoint] = []
        path.applyWithBlock { el in
            let e = el.pointee
            let n: Int
            switch e.type { case .moveToPoint, .addLineToPoint: n = 1; case .addQuadCurveToPoint: n = 2; case .addCurveToPoint: n = 3; default: n = 0 }
            if n > 0 { pts.append(e.points[n - 1]) }
        }
        guard pts.count > 2 else { return }
        ctx.setFillColor(color)
        let total = CGFloat(count)
        for i in 0..<count {
            let t = tRange.lowerBound + (tRange.upperBound - tRange.lowerBound) * CGFloat(i) / max(1, total - 1)
            let f = t * CGFloat(pts.count - 1)
            let k = min(Int(f), pts.count - 2)
            let a = pts[k], b = pts[k + 1], u = f - CGFloat(k)
            var p = CGPoint(x: a.x + (b.x - a.x) * u, y: a.y + (b.y - a.y) * u)
            p.x -= inset * (p.x > 0.5 ? 1 : 0)
            ctx.fillEllipse(in: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
        }
    }

    private static func wing(species: Int) -> Data {
        let ctx = context()
        let fw = forewing(), hw = hindwing()
        switch species {
        case 0:   // Ember: deep orange, black veins and margins with white dots
            for (path, inner, outer) in [(hw, c(0.95, 0.55, 0.12), c(0.85, 0.36, 0.04)), (fw, c(0.97, 0.58, 0.14), c(0.88, 0.38, 0.05))] {
                gradientFill(ctx, path, inner: inner, outer: outer)
                ctx.saveGState()
                ctx.addPath(path); ctx.clip()
                veins(ctx, color: c(0.06, 0.04, 0.03), width: 0.014)
                ctx.addPath(path)
                ctx.setStrokeColor(c(0.05, 0.035, 0.03)); ctx.setLineWidth(0.11); ctx.strokePath()
                ctx.restoreGState()
            }
            // Black wingtip with pale spots
            ctx.saveGState(); ctx.addPath(fw); ctx.clip()
            ctx.setFillColor(c(0.05, 0.035, 0.03))
            ctx.fillEllipse(in: CGRect(x: 0.62, y: -0.1, width: 0.6, height: 0.42))
            ctx.setFillColor(c(0.98, 0.9, 0.72))
            for (x, y, r) in [(0.78, 0.16, 0.026), (0.86, 0.22, 0.022), (0.72, 0.1, 0.02), (0.84, 0.12, 0.018)] {
                ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
            }
            ctx.restoreGState()
            ctx.saveGState(); ctx.addPath(fw); ctx.addPath(hw); ctx.clip()
            dots(ctx, along: fw, inset: 0.025, color: c(0.98, 0.95, 0.88), radius: 0.011, count: 7, tRange: 0.45...0.8)
            dots(ctx, along: hw, inset: 0.025, color: c(0.98, 0.95, 0.88), radius: 0.012, count: 7, tRange: 0.3...0.75)
            ctx.restoreGState()
        case 1:   // Azure: bright blue fading to black margins, white fringe
            for path in [hw, fw] {
                gradientFill(ctx, path, inner: c(0.45, 0.72, 1.0), outer: c(0.08, 0.28, 0.78))
                ctx.saveGState()
                ctx.addPath(path); ctx.clip()
                veins(ctx, color: c(0.1, 0.22, 0.5, 0.5), width: 0.008)
                ctx.addPath(path)
                ctx.setStrokeColor(c(0.97, 0.97, 0.95)); ctx.setLineWidth(0.05); ctx.strokePath()
                ctx.addPath(path)
                ctx.setStrokeColor(c(0.04, 0.05, 0.1)); ctx.setLineWidth(0.032); ctx.strokePath()
                ctx.restoreGState()
            }
            ctx.saveGState(); ctx.addPath(hw); ctx.clip()
            ctx.setFillColor(c(0.05, 0.05, 0.08))
            ctx.fillEllipse(in: CGRect(x: 0.46, y: 0.78, width: 0.07, height: 0.07))
            ctx.setFillColor(c(0.98, 0.6, 0.15))
            ctx.fillEllipse(in: CGRect(x: 0.475, y: 0.795, width: 0.04, height: 0.04))
            ctx.restoreGState()
        default:  // Lemon: pale sulphur yellow with a green flush and a small orange spot on each wing
            for path in [hw, fw] {
                gradientFill(ctx, path, inner: c(0.86, 0.9, 0.55), outer: c(0.99, 0.93, 0.5))
                ctx.saveGState()
                ctx.addPath(path); ctx.clip()
                veins(ctx, color: c(0.75, 0.7, 0.3, 0.6), width: 0.008)
                ctx.restoreGState()
            }
            ctx.setFillColor(c(0.95, 0.5, 0.1))
            ctx.fillEllipse(in: CGRect(x: 0.42, y: 0.29, width: 0.045, height: 0.045))
            ctx.fillEllipse(in: CGRect(x: 0.38, y: 0.68, width: 0.05, height: 0.05))
            ctx.addPath(fw); ctx.addPath(hw)
            ctx.setStrokeColor(c(0.7, 0.6, 0.25, 0.5)); ctx.setLineWidth(0.01); ctx.strokePath()
        }
        return data(ctx)
    }

    private static func body() -> Data {
        let ctx = context()
        // Body runs down the middle (s = 0.5); head at the top, antennae beyond it.
        ctx.setStrokeColor(c(0.06, 0.05, 0.04)); ctx.setLineWidth(0.035); ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: 0.48, y: 0.14)); ctx.addQuadCurve(to: CGPoint(x: 0.12, y: 0.0), control: CGPoint(x: 0.35, y: 0.02))
        ctx.move(to: CGPoint(x: 0.52, y: 0.14)); ctx.addQuadCurve(to: CGPoint(x: 0.88, y: 0.0), control: CGPoint(x: 0.65, y: 0.02))
        ctx.strokePath()
        ctx.setFillColor(c(0.06, 0.05, 0.04))
        ctx.fillEllipse(in: CGRect(x: 0.08, y: -0.02, width: 0.07, height: 0.05))
        ctx.fillEllipse(in: CGRect(x: 0.85, y: -0.02, width: 0.07, height: 0.05))
        ctx.setFillColor(c(0.1, 0.08, 0.06))
        ctx.fillEllipse(in: CGRect(x: 0.36, y: 0.1, width: 0.28, height: 0.12))     // head
        ctx.setFillColor(c(0.13, 0.1, 0.07))
        ctx.fillEllipse(in: CGRect(x: 0.3, y: 0.18, width: 0.4, height: 0.3))       // thorax
        ctx.setFillColor(c(0.11, 0.09, 0.07))
        ctx.fillEllipse(in: CGRect(x: 0.36, y: 0.42, width: 0.28, height: 0.58))    // abdomen
        return data(ctx)
    }

    private static func shadow() -> Data {
        let ctx = context()
        let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                           colors: [c(0, 0, 0, 0.75), c(0, 0, 0, 0)] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(g, startCenter: CGPoint(x: 0.5, y: 0.5), startRadius: 0, endCenter: CGPoint(x: 0.5, y: 0.5),
                               endRadius: 0.5, options: [])
        return data(ctx)
    }
}
