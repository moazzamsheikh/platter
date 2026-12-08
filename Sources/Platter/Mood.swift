import AppKit
import simd

/// How strongly the room takes on the colours of the album that's playing.
enum RoomMood: String, CaseIterable {
    case off, subtle, vivid

    var title: String {
        switch self {
        case .off: "Off"
        case .subtle: "Subtle"
        case .vivid: "Vivid"
        }
    }

    /// (how far the lamp moves to the album colour, how much the whole room is tinted)
    var strength: (lamp: Float, grade: Float) {
        switch self {
        case .off: (0, 0)
        case .subtle: (0.55, 0.035)
        case .vivid: (0.92, 0.07)
        }
    }
}

enum AlbumMood {
    /// Colour of the lamp's light as rendered (linear RGB, see render/build_scene.py).
    static let renderedLamp = SIMD3<Float>(1.0, 0.68, 0.40)
    static let lumaWeights = SIMD3<Float>(0.2126, 0.7152, 0.0722)

    /// The most striking colour on a cover, or nil when the cover is basically black, white or grey.
    static func accent(of image: NSImage) -> NSColor? {
        guard let cg = image.cgImageValue else { return nil }
        let n = 32
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))

        let bins = 24
        var weight = [Double](repeating: 0, count: bins)
        var sum = [SIMD3<Double>](repeating: .zero, count: bins)
        var colourful = 0.0
        for i in 0..<(n * n) {
            let r = Double(px[i * 4]) / 255, g = Double(px[i * 4 + 1]) / 255, b = Double(px[i * 4 + 2]) / 255
            let mx = max(r, g, b), mn = min(r, g, b)
            let v = mx, s = mx > 0 ? (mx - mn) / mx : 0
            guard v > 0.15, s > 0.12 else { continue }
            var h: Double
            if mx == r { h = (g - b) / (mx - mn) } else if mx == g { h = 2 + (b - r) / (mx - mn) } else { h = 4 + (r - g) / (mx - mn) }
            h = (h / 6).truncatingRemainder(dividingBy: 1)
            if h < 0 { h += 1 }
            let w = s * s * v
            let bin = min(bins - 1, Int(h * Double(bins)))
            weight[bin] += w
            sum[bin] += SIMD3(r, g, b) * w
            colourful += w
        }
        // Too little colour: leave the lamp warm white.
        guard colourful / Double(n * n) > 0.02 else { return nil }
        // Strongest hue, smoothed with its neighbours.
        let best = (0..<bins).max { a, b in
            let wa = weight[a] + 0.5 * (weight[(a + 1) % bins] + weight[(a + bins - 1) % bins])
            let wb = weight[b] + 0.5 * (weight[(b + 1) % bins] + weight[(b + bins - 1) % bins])
            return wa < wb
        }!
        var w = 0.0, c = SIMD3<Double>.zero
        for k in [best, (best + 1) % bins, (best + bins - 1) % bins] { w += weight[k]; c += sum[k] }
        guard w > 0 else { return nil }
        let avg = c / w
        return NSColor(srgbRed: avg.x, green: avg.y, blue: avg.z, alpha: 1)
    }

    static func mood(for image: NSImage?, setting: RoomMood) -> PlateRenderer.Mood {
        let k = setting.strength
        guard k.lamp > 0, let image, let accent = accent(of: image)?.usingColorSpace(.sRGB) else { return .neutral }
        // A light colour: full brightness, saturation kept between pastel and neon.
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        accent.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        let light = NSColor(hue: h, saturation: min(max(s, 0.4), 0.8), brightness: 1, alpha: 1)
        let target = linear(light)

        // Multiplier that turns the rendered warm lamp into the album colour at the same brightness.
        var lamp = target / renderedLamp
        lamp *= simd_dot(renderedLamp, lumaWeights) / max(simd_dot(target, lumaWeights), 0.01)
        lamp = simd_min(lamp, SIMD3(repeating: 4))
        lamp = SIMD3(repeating: 1) + (lamp - SIMD3(repeating: 1)) * k.lamp

        // A faint wash of the same colour over the whole room, keeping overall brightness.
        var grade = target / max(simd_dot(target, lumaWeights), 0.01)
        grade = SIMD3(repeating: 1) + (grade - SIMD3(repeating: 1)) * k.grade
        grade /= simd_dot(grade, lumaWeights)
        return PlateRenderer.Mood(lamp: lamp, grade: grade)
    }

    private static func linear(_ c: NSColor) -> SIMD3<Float> {
        func f(_ x: CGFloat) -> Float {
            let x = Float(x)
            return x <= 0.04045 ? x / 12.92 : powf((x + 0.055) / 1.055, 2.4)
        }
        return SIMD3(f(c.redComponent), f(c.greenComponent), f(c.blueComponent))
    }
}
