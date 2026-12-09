import Foundation
import simd

/// Where the tonearm is in the photo: the camera and turntable geometry exported from Blender,
/// so the arm can be drawn at any angle in exact perspective.
struct ArmRig {
    let P: [SIMD4<Double>]               // 3 rows: world -> image pixels (top-left origin)
    let turntable: simd_double4x4
    let pivot: SIMD3<Double>             // in turntable space
    let length: Double
    let rest, lead, end, liftMax: Double // degrees
    let center: SIMD2<Double>
    let rLead, rEnd: Double
    let width, height: Double            // full image in pixels

    init?(meta: PlateMeta, style: String = "modern") {
        guard let g = meta.geometry, g.P.count == 3, g.turntable.count == 4 else { return nil }
        let st = g.styles?[style]
        P = g.P.map { SIMD4($0[0], $0[1], $0[2], $0[3]) }
        turntable = simd_double4x4(rows: (st?.turntable ?? g.turntable).map { SIMD4($0[0], $0[1], $0[2], $0[3]) })
        let a = st?.arm ?? g.arm
        pivot = SIMD3(a.pivot[0], a.pivot[1], a.pivot[2])
        length = a.length
        rest = a.rest; lead = a.lead; end = a.end; liftMax = a.lift
        center = SIMD2(a.center[0], a.center[1])
        rLead = a.rLead; rEnd = a.rEnd
        width = Double(meta.width); height = Double(meta.height)
    }

    /// Maps a point (x, y) in the arm's own plane (origin at the pivot, +y along the arm) to image pixels.
    func plane(yaw: Double, lift: Double) -> simd_double3x3 {
        let z = yaw * .pi / 180, x = lift * .pi / 180
        let rz = simd_double4x4(rows: [SIMD4(cos(z), -sin(z), 0, 0), SIMD4(sin(z), cos(z), 0, 0),
                                       SIMD4(0, 0, 1, 0), SIMD4(0, 0, 0, 1)])
        let rx = simd_double4x4(rows: [SIMD4(1, 0, 0, 0), SIMD4(0, cos(x), -sin(x), 0),
                                       SIMD4(0, sin(x), cos(x), 0), SIMD4(0, 0, 0, 1)])
        var t = matrix_identity_double4x4
        t.columns.3 = SIMD4(pivot, 1)
        let a = turntable * t * rz * rx
        func project(_ v: SIMD4<Double>) -> SIMD3<Double> { SIMD3(dot(P[0], v), dot(P[1], v), dot(P[2], v)) }
        return simd_double3x3(columns: (project(a.columns.0), project(a.columns.1), project(a.columns.3)))
    }

    /// Matrix taking image uv (0...1) to the uv of a sprite rendered at `spriteYaw` (unlifted) inside `rect`,
    /// so that sprite shows the arm at (yaw, lift).
    func spriteMatrix(yaw: Double, lift: Double, spriteYaw: Double, rect: [Double]) -> simd_float3x3 {
        let b = simd_double3x3(diagonal: SIMD3(width, height, 1))
        let s = simd_double3x3(rows: [SIMD3(1 / (width * rect[2]), 0, -rect[0] / rect[2]),
                                      SIMD3(0, 1 / (height * rect[3]), -rect[1] / rect[3]),
                                      SIMD3(0, 0, 1)])
        let m = s * plane(yaw: spriteYaw, lift: 0) * plane(yaw: yaw, lift: lift).inverse * b
        return simd_float3x3(columns: (SIMD3<Float>(m.columns.0), SIMD3<Float>(m.columns.1), SIMD3<Float>(m.columns.2)))
    }

    /// Distance of the stylus from the record's centre at this arm angle.
    func radius(atYaw yaw: Double) -> Double {
        let a = yaw * .pi / 180
        let s = SIMD2(pivot.x - length * sin(a), pivot.y + length * cos(a))
        return simd_length(s - center)
    }

    /// Arm angle for a point in the song (0 = lead-in groove, 1 = run-out).
    func yaw(forProgress p: Double) -> Double {
        let target = rLead + (rEnd - rLead) * min(max(p, 0), 1)
        var lo = end - 8, hi = lead + 8          // radius grows with the angle in this range
        for _ in 0..<40 {
            let mid = (lo + hi) / 2
            if radius(atYaw: mid) < target { lo = mid } else { hi = mid }
        }
        return (lo + hi) / 2
    }

    func progress(forYaw yaw: Double) -> Double { (radius(atYaw: yaw) - rLead) / (rEnd - rLead) }

    /// An image point (pixels) as a position in the turntable's plane at arm height, relative to the pivot.
    func deckPoint(imageX x: Double, imageY y: Double) -> SIMD2<Double> {
        let q = plane(yaw: 0, lift: 0).inverse * SIMD3(x, y, 1)
        return SIMD2(q.x / q.z, q.y / q.z)
    }

    /// Arm angle pointing at an image point.
    func yaw(pointingAt x: Double, _ y: Double) -> Double {
        let d = deckPoint(imageX: x, imageY: y)
        var a = atan2(-d.x, d.y) * 180 / .pi
        if a < 0 { a += 360 }
        return a
    }

    /// Whether an image point is on the arm (tube, headshell or counterweight) at this angle.
    func isOnArm(imageX x: Double, imageY y: Double, yaw: Double) -> Bool {
        let d = deckPoint(imageX: x, imageY: y)
        let a = yaw * .pi / 180
        let along = -d.x * sin(a) + d.y * cos(a)
        let across = d.x * cos(a) + d.y * sin(a)
        return along > -0.07 && along < length + 0.03 && abs(across) < 0.02
    }
}

/// A hinged lid (the suitcase player's): turns about an axis along the turntable's x direction.
struct LidRig {
    let P: [SIMD4<Double>]
    let turntable: simd_double4x4
    let hinge: SIMD3<Double>
    let open: Double
    let planeZ: Double
    let width, height: Double

    init?(meta: PlateMeta, style: String) {
        guard let g = meta.geometry, let st = g.styles?[style], let lid = st.lid else { return nil }
        P = g.P.map { SIMD4($0[0], $0[1], $0[2], $0[3]) }
        turntable = simd_double4x4(rows: st.turntable.map { SIMD4($0[0], $0[1], $0[2], $0[3]) })
        hinge = SIMD3(lid.hinge[0], lid.hinge[1], lid.hinge[2])
        open = lid.open
        planeZ = lid.planeZ
        width = Double(meta.width); height = Double(meta.height)
    }

    /// The lid's middle plane at an opening angle (degrees), lid coordinates (x, y) -> image pixels.
    func plane(angle: Double) -> simd_double3x3 {
        let x = -angle * .pi / 180
        let rx = simd_double4x4(rows: [SIMD4(1, 0, 0, 0), SIMD4(0, cos(x), -sin(x), 0),
                                       SIMD4(0, sin(x), cos(x), 0), SIMD4(0, 0, 0, 1)])
        var t = matrix_identity_double4x4
        t.columns.3 = SIMD4(hinge, 1)
        let a = turntable * t * rx
        func project(_ v: SIMD4<Double>) -> SIMD3<Double> { SIMD3(dot(P[0], v), dot(P[1], v), dot(P[2], v)) }
        return simd_double3x3(columns: (project(a.columns.0), project(a.columns.1), project(a.columns.2 * planeZ + a.columns.3)))
    }

    func spriteMatrix(angle: Double, spriteAngle: Double, rect: [Double]) -> simd_float3x3 {
        let b = simd_double3x3(diagonal: SIMD3(width, height, 1))
        let s = simd_double3x3(rows: [SIMD3(1 / (width * rect[2]), 0, -rect[0] / rect[2]),
                                      SIMD3(0, 1 / (height * rect[3]), -rect[1] / rect[3]),
                                      SIMD3(0, 0, 1)])
        let m = s * plane(angle: spriteAngle) * plane(angle: angle).inverse * b
        return simd_float3x3(columns: (SIMD3<Float>(m.columns.0), SIMD3<Float>(m.columns.1), SIMD3<Float>(m.columns.2)))
    }
}

/// Opens the lid when music starts and closes it after a quiet spell.
final class LidAnimator {
    let rig: LidRig
    private(set) var angle: Double = 0
    private var velocity = 0.0
    private var lastTime: Double?
    private var quietSince: Double?
    /// Forced open (e.g. the user clicked the case) until this time.
    var holdOpenUntil: Double = 0
    private(set) var isMoving = false

    init(rig: LidRig, open: Bool) {
        self.rig = rig
        angle = open ? rig.open : 0
    }

    var isOpen: Bool { angle > rig.open * 0.9 }

    func step(now: Double, playing: Bool) {
        let dt = min(max(now - (lastTime ?? now), 0), 0.1)
        lastTime = now
        if playing { quietSince = nil } else if quietSince == nil { quietSince = now }
        let wantOpen = playing || now < holdOpenUntil || (quietSince.map { now - $0 < 25 } ?? false)
        let target = wantOpen ? rig.open : 0
        // A soft spring, a little slower closing (it's heavier going down... and you don't want it slamming).
        let w = wantOpen ? 4.2 : 3.4
        velocity += (w * w * (target - angle) - 2 * w * velocity) * dt
        angle += velocity * dt
        angle = min(max(angle, -1), rig.open + 2)
        isMoving = abs(target - angle) > 0.05 || abs(velocity) > 0.05 || (quietSince.map { now - $0 < 26 } ?? false)
    }
}

/// Moves the tonearm like a real one: lifts, swings over and lowers onto the record when you press play,
/// follows the groove while the song plays, and goes back to its rest when you stop.
final class Tonearm {
    let rig: ArmRig
    private(set) var yaw: Double
    private(set) var lift: Double = 0
    private var velocity = 0.0
    private var lastTime: Double?
    private var pausedSince: Double?

    /// Set while the user holds the arm.
    var dragYaw: Double?

    init(rig: ArmRig) {
        self.rig = rig
        yaw = rig.rest
    }

    /// Whether the arm is (or will be) moving on its own, so the view needs to keep drawing.
    private(set) var isMoving = false

    /// Advances the arm to `now` (seconds). `progress` is nil when nothing is loaded.
    func step(now: Double, playing: Bool, progress: Double?) {
        let dt = min(max(now - (lastTime ?? now), 0), 0.1)
        lastTime = now

        var target = rig.rest
        var down = true
        if let d = dragYaw {
            target = min(max(d, rig.end - 2), rig.rest)
            down = false
        } else if playing, let p = progress {
            target = rig.yaw(forProgress: p)
            pausedSince = nil
        } else if progress != nil {
            // Just paused: hold the needle up over the groove for a moment, then put the arm away.
            if pausedSince == nil { pausedSince = now }
            if now - pausedSince! < 0.8, lift > 0.01 || abs(yaw - rig.rest) > 1 {
                target = yaw
                down = false
            }
        }

        let far = abs(target - yaw) > 0.6
        let liftTarget = (!down || far) ? rig.liftMax : 0
        let liftRate = rig.liftMax / 0.45
        if lift < liftTarget { lift = min(liftTarget, lift + liftRate * dt) }
        else if lift > liftTarget { lift = max(liftTarget, lift - liftRate * 0.8 * dt) }

        if dragYaw != nil {
            yaw += (target - yaw) * min(1, dt * 18)
            velocity = 0
        } else if far {
            // Swing only once the needle is clear of the record.
            if lift >= rig.liftMax * 0.95 {
                let w = 5.0                                      // critically damped spring
                let acc = w * w * (target - yaw) - 2 * w * velocity
                velocity += acc * dt
                velocity = min(max(velocity, -55), 55)
                yaw += velocity * dt
            }
        } else {
            // In the groove: follow the song directly.
            yaw += (target - yaw) * min(1, dt * 6)
            velocity = 0
        }
        isMoving = dragYaw != nil || abs(target - yaw) > 0.02 || abs(lift - liftTarget) > 0.001 || (pausedSince.map { now - $0 < 1 } ?? false)
    }
}
