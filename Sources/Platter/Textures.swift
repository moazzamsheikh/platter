import AppKit
import CoreGraphics

/// Deterministic random numbers so the room looks the same every launch.
struct SeededRandom {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
    mutating func range(_ a: Double, _ b: Double) -> Double { a + (b - a) * next() }
}

struct RGB {
    var r, g, b: Double
    var cg: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }
    func cg(_ a: Double) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    func scaled(_ k: Double) -> RGB { RGB(r: min(1, r * k), g: min(1, g * k), b: min(1, b * k)) }
    var luminance: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
}

/// Procedural textures for the listening room (no image assets needed).
enum Tex {
    static func make(_ w: Int, _ h: Int, _ draw: (CGContext) -> Void) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .high
        draw(ctx)
        return ctx.makeImage()!
    }

    static func noise(_ ctx: CGContext, w: Int, h: Int, count: Int, alpha: ClosedRange<Double>, seed: UInt64) {
        var rnd = SeededRandom(seed)
        for _ in 0..<count {
            let v = rnd.next() > 0.5 ? 1.0 : 0.0
            ctx.setFillColor(CGColor(gray: v, alpha: rnd.range(alpha.lowerBound, alpha.upperBound)))
            let s = rnd.range(1, 3)
            ctx.fill(CGRect(x: rnd.range(0, Double(w)), y: rnd.range(0, Double(h)), width: s, height: s))
        }
    }

    /// Wood with grain running horizontally (along the texture's u axis).
    static func wood(base: RGB, size: Int = 1024, seed: UInt64 = 1) -> CGImage {
        make(size, size) { ctx in
            var rnd = SeededRandom(seed)
            ctx.setFillColor(base.cg)
            ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
            let S = Double(size)
            // Broad colour bands
            for _ in 0..<26 {
                let y = rnd.range(0, S)
                let h = rnd.range(10, 60)
                ctx.setFillColor((rnd.next() > 0.5 ? base.scaled(0.82) : base.scaled(1.12)).cg(rnd.range(0.10, 0.30)))
                ctx.fill(CGRect(x: 0, y: y, width: S, height: h))
            }
            // Fine grain lines
            for i in 0..<220 {
                let y0 = rnd.range(-20, S + 20)
                let amp = rnd.range(1, 7), freq = rnd.range(0.6, 2.4), phase = rnd.range(0, 6.28)
                let path = CGMutablePath()
                path.move(to: CGPoint(x: 0, y: y0))
                var x = 0.0
                while x <= S {
                    path.addLine(to: CGPoint(x: x, y: y0 + sin(x / S * .pi * 2 * freq + phase) * amp))
                    x += 6
                }
                let dark = i % 3 != 0
                ctx.addPath(path)
                ctx.setStrokeColor((dark ? base.scaled(0.55) : base.scaled(1.3)).cg(rnd.range(0.08, 0.32)))
                ctx.setLineWidth(rnd.range(0.6, dark ? 2.6 : 1.4))
                ctx.strokePath()
            }
            noise(ctx, w: size, h: size, count: size * 6, alpha: 0.02...0.06, seed: seed &+ 7)
        }
    }

    /// Warm painted plaster for the wall.
    static func plaster(base: RGB, size: Int = 1024, seed: UInt64 = 3) -> CGImage {
        make(size, size) { ctx in
            var rnd = SeededRandom(seed)
            ctx.setFillColor(base.cg)
            ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            for _ in 0..<180 {
                let c = CGPoint(x: rnd.range(0, Double(size)), y: rnd.range(0, Double(size)))
                let r = rnd.range(20, 160)
                let shade = rnd.next() > 0.5 ? base.scaled(0.93) : base.scaled(1.05)
                let g = CGGradient(colorsSpace: space, colors: [shade.cg(rnd.range(0.10, 0.35)), shade.cg(0)] as CFArray,
                                   locations: [0, 1])!
                ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: r, options: [])
            }
            noise(ctx, w: size, h: size, count: size * 10, alpha: 0.015...0.04, seed: seed &+ 11)
        }
    }

    /// Oak floor planks (planks run along u).
    static func floor(size: Int = 1024) -> CGImage {
        let planks = 6
        let plankH = size / planks
        let woods = (0..<planks).map { i -> CGImage in
            let tone = 0.85 + 0.15 * Double((i * 7) % 5) / 4
            return wood(base: RGB(r: 0.34 * tone, g: 0.22 * tone, b: 0.14 * tone), size: 512, seed: UInt64(40 + i))
        }
        return make(size, size) { ctx in
            for i in 0..<planks {
                let rect = CGRect(x: 0, y: i * plankH, width: size, height: plankH)
                ctx.draw(woods[i], in: rect)
                ctx.setFillColor(CGColor(gray: 0, alpha: 0.55))
                ctx.fill(CGRect(x: 0, y: i * plankH, width: size, height: 2))
                // A butt joint somewhere along each plank
                let jx = (i * 397) % size
                ctx.fill(CGRect(x: jx, y: i * plankH, width: 2, height: plankH))
            }
        }
    }

    /// Credenza front: vertical slats.
    static func slats(base: RGB, size: Int = 1024) -> CGImage {
        let w = wood(base: base, size: size, seed: 21)
        return make(size, size) { ctx in
            // rotate grain to vertical
            ctx.translateBy(x: CGFloat(size), y: 0)
            ctx.rotate(by: .pi / 2)
            ctx.draw(w, in: CGRect(x: 0, y: 0, width: size, height: size))
            ctx.rotate(by: -.pi / 2)
            ctx.translateBy(x: -CGFloat(size), y: 0)
            let slat = size / 24
            for i in 0..<24 {
                ctx.setFillColor(CGColor(gray: 0, alpha: 0.45))
                ctx.fill(CGRect(x: i * slat, y: 0, width: 3, height: size))
                ctx.setFillColor(CGColor(gray: 1, alpha: 0.06))
                ctx.fill(CGRect(x: i * slat + 3, y: 0, width: 2, height: size))
            }
        }
    }

    /// Top face of the record: grooves, run-out and the album-art label.
    static func recordTop(label: CGImage?, size: Int = 1024) -> CGImage {
        make(size, size) { ctx in
            let S = CGFloat(size)
            let c = CGPoint(x: S / 2, y: S / 2)
            ctx.setFillColor(CGColor(gray: 0.035, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: S, height: S))
            var r = S * 0.5 * 0.97
            var i = 0
            while r > S * 0.5 * 0.36 {
                let gap = i % 34 == 33
                ctx.setStrokeColor(CGColor(gray: gap ? 0.0 : (i % 2 == 0 ? 0.16 : 0.10), alpha: 1))
                ctx.setLineWidth(gap ? 3 : 1)
                ctx.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                r -= gap ? 3.5 : 1.6
                i += 1
            }
            ctx.setStrokeColor(CGColor(gray: 0.2, alpha: 1))
            ctx.setLineWidth(S * 0.012)
            ctx.strokeEllipse(in: CGRect(x: c.x - S * 0.49, y: c.y - S * 0.49, width: S * 0.98, height: S * 0.98))

            let lr = S * 0.5 * 0.34
            let labelRect = CGRect(x: c.x - lr, y: c.y - lr, width: lr * 2, height: lr * 2)
            ctx.saveGState()
            ctx.addEllipse(in: labelRect)
            ctx.clip()
            if let label {
                ctx.draw(label, in: aspectFill(label, in: labelRect))
            } else {
                let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   colors: [RGB(r: 0.93, g: 0.42, b: 0.18).cg, RGB(r: 0.72, g: 0.14, b: 0.20).cg] as CFArray,
                                   locations: [0, 1])!
                ctx.drawLinearGradient(g, start: CGPoint(x: c.x, y: labelRect.maxY), end: CGPoint(x: c.x, y: labelRect.minY), options: [])
            }
            ctx.restoreGState()
            // Spindle hole
            ctx.setFillColor(CGColor(gray: 0.02, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: c.x - S * 0.012, y: c.y - S * 0.012, width: S * 0.024, height: S * 0.024))
        }
    }

    /// Record spine with the album and artist printed on it.
    static func spine(title: String, artist: String, color: RGB) -> CGImage {
        let w = 40, h = 640
        return make(w, h) { ctx in
            ctx.setFillColor(color.cg)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.18))
            ctx.fill(CGRect(x: 0, y: 0, width: 3, height: h))
            ctx.fill(CGRect(x: w - 3, y: 0, width: 3, height: h))
            let ink: NSColor = color.luminance > 0.55 ? NSColor(white: 0.1, alpha: 0.85) : NSColor(white: 0.97, alpha: 0.9)
            let text = "\(artist.uppercased())  ·  \(title)"
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 20, weight: .semibold),
                                                        .foregroundColor: ink]
            let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = ns
            ctx.translateBy(x: CGFloat(w) / 2 + 7, y: CGFloat(h) - 24)
            ctx.rotate(by: -.pi / 2)
            NSAttributedString(string: text, attributes: attrs).draw(at: .zero)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// Plain paper / cardboard for sleeve edges.
    static func cardboard(_ base: RGB) -> CGImage {
        make(64, 64) { ctx in
            ctx.setFillColor(base.cg)
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            noise(ctx, w: 64, h: 64, count: 300, alpha: 0.03...0.08, seed: 5)
        }
    }

    /// Window light shape projected onto the wall (four panes).
    static func windowGobo(size: Int = 512) -> CGImage {
        make(size, size) { ctx in
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
            let S = CGFloat(size)
            let frame = CGRect(x: S * 0.2, y: S * 0.15, width: S * 0.6, height: S * 0.7)
            let bar = S * 0.018
            let paneW = (frame.width - bar) / 2, paneH = (frame.height - bar) / 2
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            for ix in 0..<2 { for iy in 0..<2 {
                ctx.fill(CGRect(x: frame.minX + CGFloat(ix) * (paneW + bar), y: frame.minY + CGFloat(iy) * (paneH + bar),
                                width: paneW, height: paneH))
            } }
        }
    }

    /// Simple equirectangular environment for reflections on metal and vinyl.
    static func environment(warm: Bool, bright: Double) -> CGImage {
        make(512, 256) { ctx in
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            let top = warm ? RGB(r: 0.30, g: 0.20, b: 0.13) : RGB(r: 0.45, g: 0.47, b: 0.50)
            let bottom = warm ? RGB(r: 0.08, g: 0.05, b: 0.03) : RGB(r: 0.20, g: 0.18, b: 0.16)
            let g = CGGradient(colorsSpace: space, colors: [bottom.scaled(bright).cg, top.scaled(bright).cg] as CFArray, locations: [0, 1])!
            ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: 256), options: [])
            // Bright soft blobs (lamp / window) for highlights
            let blobs: [(CGPoint, CGFloat, RGB)] = warm
                ? [(CGPoint(x: 330, y: 170), 50, RGB(r: 1.0, g: 0.75, b: 0.45)), (CGPoint(x: 110, y: 190), 70, RGB(r: 0.45, g: 0.40, b: 0.38))]
                : [(CGPoint(x: 120, y: 175), 80, RGB(r: 1.0, g: 0.97, b: 0.92)), (CGPoint(x: 360, y: 200), 60, RGB(r: 0.8, g: 0.8, b: 0.8))]
            for (c, r, col) in blobs {
                let bg = CGGradient(colorsSpace: space, colors: [col.cg(min(1, 0.9 * bright)), col.cg(0)] as CFArray, locations: [0, 1])!
                ctx.drawRadialGradient(bg, startCenter: c, startRadius: 0, endCenter: c, endRadius: r, options: [])
            }
        }
    }

    /// Speaker grille cloth.
    static func grille(size: Int = 256) -> CGImage {
        make(size, size) { ctx in
            ctx.setFillColor(CGColor(gray: 0.10, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
            for i in stride(from: 0, to: size, by: 3) {
                ctx.setFillColor(CGColor(gray: 0.16, alpha: 1))
                ctx.fill(CGRect(x: i, y: 0, width: 1, height: size))
                ctx.fill(CGRect(x: 0, y: i, width: size, height: 1))
            }
        }
    }

    static func aspectFill(_ img: CGImage, in rect: CGRect) -> CGRect {
        let iw = CGFloat(img.width), ih = CGFloat(img.height)
        let s = max(rect.width / iw, rect.height / ih)
        let w = iw * s, h = ih * s
        return CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }

    /// Average colour of an image (for a record's spine).
    static func averageColor(_ img: CGImage) -> RGB {
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .medium
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return RGB(r: Double(px[0]) / 255, g: Double(px[1]) / 255, b: Double(px[2]) / 255)
    }
}

extension NSImage {
    var cgImageValue: CGImage? { cgImage(forProposedRect: nil, context: nil, hints: nil) }
}
