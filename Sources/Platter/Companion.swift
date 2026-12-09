import AppKit

/// How the plush bear feels, shown by its embroidered face.
enum BearMood: String, CaseIterable {
    case neutral, happy, excited, chill, soft, sleepy, surprised

    var title: String {
        switch self {
        case .neutral: "Content"
        case .happy: "Happy"
        case .excited: "Excited"
        case .chill: "Chilled out"
        case .soft: "Wistful"
        case .sleepy: "Sleepy"
        case .surprised: "Surprised"
        }
    }

    /// Whether the eyes are open (and so can blink).
    var opensEyes: Bool { ![.happy, .sleepy].contains(self) }

    /// Reads the mood of a song from its cover: warm, bright and colourful feels upbeat; dark and blue feels
    /// wistful; muted feels mellow. Tracks get a stable variation so similar covers don't all look the same.
    static func forSong(cover: NSImage?, trackID: String, playing: Bool, pausedFor: TimeInterval, hour: Int) -> BearMood {
        guard playing else {
            if trackID.isEmpty { return hour >= 23 || hour < 6 ? .sleepy : .neutral }
            return pausedFor > 90 ? .sleepy : .chill
        }
        let seed = trackID.unicodeScalars.reduce(UInt32(7)) { $0 &* 31 &+ $1.value }
        let flip = seed % 3 == 0
        guard let cover, let s = stats(cover) else { return flip ? .happy : .neutral }
        let warm = s.hue < 0.14 || s.hue > 0.88           // red, orange, yellow, pink
        let cool = s.hue > 0.45 && s.hue < 0.78           // cyan, blue, violet
        if s.saturation < 0.18 { return s.brightness < 0.35 ? .soft : (flip ? .neutral : .chill) }
        if cool && s.brightness < 0.5 { return .soft }
        if warm && s.saturation > 0.45 && s.brightness > 0.5 { return flip ? .excited : .happy }
        if s.brightness > 0.6 { return flip ? .happy : .neutral }
        return flip ? .chill : .neutral
    }

    private static func stats(_ image: NSImage) -> (hue: Double, saturation: Double, brightness: Double)? {
        guard let cg = image.cgImageValue else { return nil }
        let n = 16
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        var sat = 0.0, bri = 0.0
        for i in 0..<(n * n) {
            let r = Double(px[i * 4]) / 255, g = Double(px[i * 4 + 1]) / 255, b = Double(px[i * 4 + 2]) / 255
            let mx = max(r, g, b), mn = min(r, g, b)
            sat += mx > 0 ? (mx - mn) / mx : 0
            bri += mx
        }
        sat /= Double(n * n); bri /= Double(n * n)
        var hue: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        if let accent = AlbumMood.accent(of: image)?.usingColorSpace(.sRGB) {
            accent.getHue(&hue, saturation: &s, brightness: &v, alpha: &a)
        }
        return (Double(hue), sat, bri)
    }
}

/// The bear's face: thread-embroidered eyes and brows on the head, mouth on the muzzle.
/// Drawn in the colours of the plush so the face blends into the rendered fabric.
enum BearArt {
    /// sRGB of the fabric as rendered (render/props.py: BEAR_FUR and BEAR_LIGHT).
    static let fur = NSColor(srgbRed: 149 / 255, green: 108 / 255, blue: 69 / 255, alpha: 1)
    static let light = NSColor(srgbRed: 206 / 255, green: 179 / 255, blue: 145 / 255, alpha: 1)
    static let thread = NSColor(srgbRed: 0.10, green: 0.065, blue: 0.05, alpha: 1)
    static let blush = NSColor(srgbRed: 0.86, green: 0.45, blue: 0.42, alpha: 1)

    // Positions in the 512 px face texture (see the projection in render/props.py).
    static let eyeY: CGFloat = 219
    static let eyeX: CGFloat = 92

    static func face(_ mood: BearMood, blink: Bool = false, look: CGFloat = 0) -> Data {
        SlotArt.render { ctx in
            fur.setFill()
            NSRect(x: 0, y: 0, width: 512, height: 512).fill()
            // Rosy cheeks for the happier moods.
            if [.happy, .excited, .surprised].contains(mood) {
                for s in [-1.0, 1.0] {
                    let c = CGPoint(x: 256 + s * 128, y: 286)
                    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                       colors: [blush.withAlphaComponent(0.55).cgColor, blush.withAlphaComponent(0).cgColor] as CFArray,
                                       locations: [0, 1])!
                    ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: 46, options: [])
                }
            }
            for s in [-1.0, 1.0] {
                let c = CGPoint(x: 256 + s * eyeX, y: eyeY)
                eye(ctx, at: c, side: s, mood: blink && mood.opensEyes ? .sleepy : mood, look: look)
                brow(ctx, at: c, side: s, mood: mood)
            }
        }
    }

    static func muzzle(_ mood: BearMood) -> Data {
        SlotArt.render { ctx in
            light.setFill()
            NSRect(x: 0, y: 0, width: 512, height: 512).fill()
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            // The stitch from the nose down (the nose itself is a real bead in the render).
            stroke(ctx, width: 9) { p in
                p.move(to: CGPoint(x: 256, y: 238))
                p.addLine(to: CGPoint(x: 256, y: mood == .surprised ? 268 : 286))
            }
            switch mood {
            case .happy, .excited:
                // Open smile, with a little tongue.
                let m = CGMutablePath()
                m.move(to: CGPoint(x: 186, y: 290))
                m.addQuadCurve(to: CGPoint(x: 326, y: 290), control: CGPoint(x: 256, y: mood == .excited ? 410 : 380))
                m.addQuadCurve(to: CGPoint(x: 186, y: 290), control: CGPoint(x: 256, y: 306))
                ctx.addPath(m)
                ctx.setFillColor(NSColor(srgbRed: 0.28, green: 0.07, blue: 0.08, alpha: 1).cgColor)
                ctx.fillPath()
                ctx.saveGState()
                ctx.addPath(m)
                ctx.clip()
                ctx.setFillColor(NSColor(srgbRed: 0.85, green: 0.42, blue: 0.45, alpha: 1).cgColor)
                ctx.fillEllipse(in: CGRect(x: 222, y: mood == .excited ? 340 : 326, width: 68, height: 60))
                ctx.restoreGState()
                stroke(ctx, width: 8) { $0.addPath(m) }
            case .surprised:
                stroke(ctx, width: 9) { $0.addEllipse(in: CGRect(x: 232, y: 282, width: 48, height: 56)) }
            case .sleepy:
                stroke(ctx, width: 8) { $0.addEllipse(in: CGRect(x: 242, y: 296, width: 28, height: 24)) }
            case .soft:
                stroke(ctx, width: 8) { p in
                    p.move(to: CGPoint(x: 214, y: 322))
                    p.addQuadCurve(to: CGPoint(x: 298, y: 322), control: CGPoint(x: 256, y: 300))
                }
            case .chill, .neutral:
                stroke(ctx, width: 8) { p in
                    p.move(to: CGPoint(x: 196, y: 292))
                    p.addQuadCurve(to: CGPoint(x: 256, y: 286), control: CGPoint(x: 222, y: mood == .chill ? 316 : 324))
                    p.addQuadCurve(to: CGPoint(x: 316, y: 292), control: CGPoint(x: 290, y: mood == .chill ? 316 : 324))
                }
            }
        }
    }

    // MARK: Pieces

    private static func stroke(_ ctx: CGContext, width: CGFloat, _ build: (CGMutablePath) -> Void) {
        let p = CGMutablePath()
        build(p)
        // Thread: dark core with a faint sheen along it, so it reads as stitched rather than printed.
        ctx.addPath(p)
        ctx.setStrokeColor(thread.cgColor)
        ctx.setLineWidth(width)
        ctx.strokePath()
        ctx.addPath(p)
        ctx.setStrokeColor(NSColor(white: 1, alpha: 0.10).cgColor)
        ctx.setLineWidth(width * 0.3)
        ctx.setLineDash(phase: 0, lengths: [6, 5])
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
    }

    private static func eye(_ ctx: CGContext, at c: CGPoint, side: CGFloat, mood: BearMood, look: CGFloat) {
        ctx.setLineCap(.round)
        switch mood {
        case .happy:
            // Smiling eyes: an upward arc.
            stroke(ctx, width: 10) { p in
                p.move(to: CGPoint(x: c.x - 24, y: c.y + 8))
                p.addQuadCurve(to: CGPoint(x: c.x + 24, y: c.y + 8), control: CGPoint(x: c.x, y: c.y - 24))
            }
        case .sleepy:
            stroke(ctx, width: 9) { p in
                p.move(to: CGPoint(x: c.x - 24, y: c.y))
                p.addQuadCurve(to: CGPoint(x: c.x + 24, y: c.y), control: CGPoint(x: c.x, y: c.y + 18))
            }
        default:
            let r: CGFloat = mood == .excited || mood == .surprised ? 23 : 20
            let dy: CGFloat = mood == .soft ? 4 : 0
            let rect = CGRect(x: c.x - r + look * 6, y: c.y - r * 1.12 + dy, width: r * 2, height: r * 2.24)
            // Satin-stitched black eye with a glint.
            ctx.setFillColor(thread.cgColor)
            ctx.fillEllipse(in: rect)
            ctx.saveGState()
            ctx.addEllipse(in: rect)
            ctx.clip()
            ctx.setStrokeColor(NSColor(white: 1, alpha: 0.07).cgColor)
            ctx.setLineWidth(2)
            for k in stride(from: rect.minX - rect.height, to: rect.maxX, by: 6) {
                ctx.move(to: CGPoint(x: k, y: rect.maxY))
                ctx.addLine(to: CGPoint(x: k + rect.height * 0.6, y: rect.minY))
            }
            ctx.strokePath()
            ctx.restoreGState()
            ctx.setFillColor(NSColor(white: 1, alpha: 0.85).cgColor)
            let g: CGFloat = mood == .excited ? 10 : 7
            ctx.fillEllipse(in: CGRect(x: rect.midX + r * 0.15, y: rect.minY + r * 0.35, width: g, height: g))
            if mood == .excited {
                ctx.fillEllipse(in: CGRect(x: rect.midX - r * 0.45, y: rect.maxY - r * 0.75, width: 5, height: 5))
            }
            if mood == .chill {
                // Relaxed lids: fur over the top third of the eye.
                ctx.setFillColor(fur.cgColor)
                ctx.fill(CGRect(x: rect.minX - 4, y: rect.minY - 4, width: rect.width + 8, height: rect.height * 0.42 + 4))
                stroke(ctx, width: 6) { p in
                    p.move(to: CGPoint(x: rect.minX - 2, y: rect.minY + rect.height * 0.42))
                    p.addLine(to: CGPoint(x: rect.maxX + 2, y: rect.minY + rect.height * 0.42))
                }
            }
        }
    }

    private static func brow(_ ctx: CGContext, at c: CGPoint, side: CGFloat, mood: BearMood) {
        let y = c.y - 48
        switch mood {
        case .soft:
            // Inner ends raised: a little wistful.
            stroke(ctx, width: 6) { p in
                p.move(to: CGPoint(x: c.x - side * 20, y: y - 8))
                p.addLine(to: CGPoint(x: c.x + side * 18, y: y + 6))
            }
        case .surprised, .excited:
            stroke(ctx, width: 6) { p in
                p.move(to: CGPoint(x: c.x - 18, y: y - 4))
                p.addQuadCurve(to: CGPoint(x: c.x + 18, y: y - 4), control: CGPoint(x: c.x, y: y - 16))
            }
        default:
            break
        }
    }
}

/// Keeps the bear's face in step with the music: picks its mood, blinks now and then, reacts when poked.
@MainActor
final class BearController {
    private let setSlot: (Int, Data) -> Void
    private(set) var mood: BearMood = .neutral
    private var shownMood: BearMood?
    private var pausedSince: Date?
    private var blinkTimer: Timer?
    private var pokeUntil: Date?
    private var lastArgs: (cover: NSImage?, trackID: String, playing: Bool)?
    var visible = true { didSet { scheduleBlink() } }

    init(setSlot: @escaping (Int, Data) -> Void) {
        self.setSlot = setSlot
    }

    func update(cover: NSImage?, trackID: String, playing: Bool, force: Bool = false) {
        lastArgs = (cover, trackID, playing)
        if playing { pausedSince = nil } else if pausedSince == nil { pausedSince = Date() }
        let paused = pausedSince.map { Date().timeIntervalSince($0) } ?? 0
        mood = BearMood.forSong(cover: cover, trackID: trackID, playing: playing, pausedFor: paused,
                                hour: Calendar.current.component(.hour, from: Date()))
        if let until = pokeUntil, until > Date() { return }
        show(mood, force: force)
        // Paused for a while: it nods off.
        if !playing, mood != .sleepy {
            DispatchQueue.main.asyncAfter(deadline: .now() + 95) { [weak self] in
                guard let self, let a = self.lastArgs else { return }
                self.update(cover: a.cover, trackID: a.trackID, playing: a.playing)
            }
        }
    }

    /// Clicked: a surprised look, then a big smile.
    func poke() {
        pokeUntil = Date().addingTimeInterval(2.4)
        show(.surprised)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in self?.show(.happy) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self else { return }
            self.pokeUntil = nil
            self.show(self.mood)
        }
    }

    private func show(_ m: BearMood, force: Bool = false) {
        guard force || m != shownMood else { return }
        setSlot(Slot.bearFace, art("face", m) { BearArt.face(m) })
        setSlot(Slot.bearMuzzle, art("muzzle", m) { BearArt.muzzle(m) })
        shownMood = m
        scheduleBlink()
    }

    private var cache: [String: Data] = [:]

    private func art(_ kind: String, _ m: BearMood, _ make: () -> Data) -> Data {
        let key = "\(kind)-\(m.rawValue)"
        if let d = cache[key] { return d }
        let d = make()
        cache[key] = d
        return d
    }

    private func scheduleBlink() {
        blinkTimer?.invalidate()
        guard visible, let m = shownMood, m.opensEyes else { return }
        blinkTimer = Timer.scheduledTimer(withTimeInterval: Double.random(in: 2.8...6.5), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let m = self.shownMood, m.opensEyes else { return }
                self.setSlot(Slot.bearFace, self.art("blink", m) { BearArt.face(m, blink: true) })
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.13) { [weak self] in
                    guard let self, let cur = self.shownMood else { return }
                    self.setSlot(Slot.bearFace, self.art("face", cur) { BearArt.face(cur) })
                    self.scheduleBlink()
                }
            }
        }
    }
}
