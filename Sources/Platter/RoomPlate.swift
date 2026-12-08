import AppKit
import Metal
import MetalKit
import ImageIO

/// Slot ids baked into the render (see render/build_scene.py).
enum Slot {
    static let label = 1, sleeve = 2, card = 3
    static let faces = [10, 11]
    static let stack = [13, 14, 15]          // 13 is the top of the pile
    static let spines = Array(20..<56)
    static let count = 64
}

enum ClickTarget: Int { case none = 0, turntable = 1, lamp = 2, shelf = 3 }

enum RoomLighting: String, CaseIterable {
    case auto, day, evening, night

    var title: String {
        switch self {
        case .auto: "Automatic (follows the clock)"
        case .day: "Day"
        case .evening: "Golden Hour"
        case .night: "Night"
        }
    }

    func resolved(at date: Date = Date()) -> RoomLighting {
        guard self == .auto else { return self }
        switch Calendar.current.component(.hour, from: date) {
        case 7..<17: return .day
        case 17..<20: return .evening
        default: return .night
        }
    }

    /// Name of the rendered plate set.
    var plate: String {
        switch resolved() {
        case .day: "day"
        case .evening: "golden"
        default: "night"
        }
    }
}

// MARK: - Assets

struct PlateMeta: Decodable {
    struct Lut: Decodable { let size: Int; let lo: Float; let hi: Float }
    let width: Int
    let height: Int
    let crop: [Int]
    let log: [Float]
    let lut: Lut
}

/// Pixel data decoded without any colour conversion.
struct RawImage {
    var data: Data
    var width: Int
    var height: Int
    var bytesPerRow: Int

    /// bits: 8 or 16. gray: one channel, otherwise RGBA.
    static func load(_ url: URL, bits: Int, gray: Bool) -> RawImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = img.width, h = img.height
        let wantModel: CGColorSpaceModel = gray ? .monochrome : .rgb
        let space = (img.colorSpace?.model == wantModel ? img.colorSpace : nil)
            ?? (gray ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB)!)
        let comps = gray ? 1 : 4
        let bpr = w * comps * bits / 8
        var info: UInt32 = gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
        if bits == 16 { info |= CGBitmapInfo.byteOrder16Little.rawValue }
        var data = Data(count: bpr * h)
        let ok = data.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(data: ptr.baseAddress, width: w, height: h, bitsPerComponent: bits,
                                      bytesPerRow: bpr, space: space, bitmapInfo: info) else { return false }
            ctx.interpolationQuality = .none
            ctx.setBlendMode(.copy)
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? RawImage(data: data, width: w, height: h, bytesPerRow: bpr) : nil
    }

    /// 8-bit RGBA whose alpha is data, not transparency: read the decoded bytes as they are (no premultiplying).
    static func loadStraightRGBA8(_ url: URL) -> RawImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
              img.bitsPerComponent == 8, img.bitsPerPixel == 32, img.alphaInfo == .last,
              let bytes = img.dataProvider?.data as Data? else { return nil }
        return RawImage(data: bytes, width: img.width, height: img.height, bytesPerRow: img.bytesPerRow)
    }

    func texture(_ device: MTLDevice, format: MTLPixelFormat) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        d.usage = .shaderRead
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        data.withUnsafeBytes {
            t.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: bytesPerRow)
        }
        return t
    }
}

final class PlateAssets {
    struct ModeSet { let base: MTLTexture; let light: MTLTexture; let gloss: MTLTexture; let tint: MTLTexture }

    let folder: URL
    let meta: PlateMeta
    let uvid: MTLTexture
    let mask: MTLTexture
    let lut: MTLTexture
    // CPU copies for hit-testing the mouse
    private let maskCPU: RawImage
    private let uvidCPU: RawImage
    private let clickCPU: RawImage
    private let device: MTLDevice
    private var modes: [String: ModeSet] = [:]

    /// The packed render lives in the app bundle (Resources/Room); during development it can also be
    /// in ~/Library/Application Support/Platter/Room.
    static func locate() -> URL? {
        var candidates: [URL] = []
        if let r = Bundle.main.resourceURL { candidates.append(r.appendingPathComponent("Room")) }
        candidates.append(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Platter/Room"))
        if let env = ProcessInfo.processInfo.environment["PLATTER_ROOM"] { candidates.insert(URL(fileURLWithPath: env), at: 0) }
        return candidates.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("meta.json").path) }
    }

    init?(folder: URL, device: MTLDevice) {
        self.folder = folder
        self.device = device
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("meta.json")),
              let meta = try? JSONDecoder().decode(PlateMeta.self, from: data),
              let uvidRaw = RawImage.load(folder.appendingPathComponent("uvid.png"), bits: 16, gray: false),
              let maskRaw = RawImage.load(folder.appendingPathComponent("mask.png"), bits: 8, gray: true),
              let clickRaw = RawImage.load(folder.appendingPathComponent("click.png"), bits: 8, gray: true),
              let uvid = uvidRaw.texture(device, format: .rgba16Unorm),
              let mask = maskRaw.texture(device, format: .r8Unorm),
              let lutData = try? Data(contentsOf: folder.appendingPathComponent("lut.bin"))
        else { return nil }
        self.meta = meta
        self.uvid = uvid
        self.mask = mask
        maskCPU = maskRaw
        uvidCPU = uvidRaw
        clickCPU = clickRaw

        let n = meta.lut.size
        let d = MTLTextureDescriptor()
        d.textureType = .type3D
        d.pixelFormat = .rgba8Unorm
        d.width = n; d.height = n; d.depth = n
        d.usage = .shaderRead
        guard let lut = device.makeTexture(descriptor: d), lutData.count == n * n * n * 4 else { return nil }
        lutData.withUnsafeBytes {
            lut.replace(region: MTLRegionMake3D(0, 0, 0, n, n, n), mipmapLevel: 0, slice: 0,
                        withBytes: $0.baseAddress!, bytesPerRow: n * 4, bytesPerImage: n * n * 4)
        }
        self.lut = lut
    }

    func mode(_ name: String) -> ModeSet? {
        if let m = modes[name] { return m }
        guard let base = RawImage.load(folder.appendingPathComponent("base_\(name).png"), bits: 8, gray: false)?
                .texture(device, format: .rgba8Unorm),
              let light = RawImage.load(folder.appendingPathComponent("light_\(name).png"), bits: 16, gray: false)?
                .texture(device, format: .rgba16Unorm),
              let gloss = RawImage.load(folder.appendingPathComponent("gloss_\(name).png"), bits: 16, gray: false)?
                .texture(device, format: .rgba16Unorm)
        else { return nil }
        // Missing tint data (older renders) just means the lamp can't change colour.
        let tint = RawImage.loadStraightRGBA8(folder.appendingPathComponent("tint_\(name).png"))?
            .texture(device, format: .rgba8Unorm)
            ?? RawImage(data: Data(count: 4), width: 1, height: 1, bytesPerRow: 4).texture(device, format: .rgba8Unorm)!
        let set = ModeSet(base: base, light: light, gloss: gloss, tint: tint)
        modes[name] = set
        return set
    }

    func keepOnly(_ names: Set<String>) { modes = modes.filter { names.contains($0.key) } }
    func loadedNames(for set: ModeSet) -> [String] { modes.filter { $0.value.base === set.base }.map(\.key) }

    /// What is under a point given in image pixel coordinates (top-left origin).
    func hit(x: Int, y: Int) -> (slot: Int?, click: ClickTarget) {
        guard x >= 0, y >= 0, x < meta.width, y < meta.height else { return (nil, .none) }
        let cx = x - meta.crop[0], cy = y - meta.crop[1]
        if cx >= 0, cy >= 0, cx < maskCPU.width, cy < maskCPU.height {
            let m = maskCPU.data[cy * maskCPU.bytesPerRow + cx]
            if m > 128 {
                let off = cy * uvidCPU.bytesPerRow + cx * 8 + 4      // blue channel (16-bit)
                let b = UInt16(uvidCPU.data[off]) | UInt16(uvidCPU.data[off + 1]) << 8
                let id = Int((Double(b) / 65535 / (Double(m) / 255) * 255).rounded())
                return (id, .none)
            }
        }
        let c = Int((Double(clickCPU.data[y * clickCPU.bytesPerRow + x])).rounded())
        return (nil, ClickTarget(rawValue: c) ?? .none)
    }
}

// MARK: - Renderer

private let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct U {
    float4 crop;     // xy origin, zw size (normalized image coords)
    float4 fill;     // screen uv -> image uv: scale xy, offset zw
    float angle;
    float fade;
    float logLo;
    float logHi;
    float lutLo;
    float lutHi;
    float2 pad;
    float4 lamp;     // multiplier for the lamp's light
    float4 grade;    // multiplier for all light
};

struct VO { float4 pos [[position]]; float2 uv; };

vertex VO vtx(uint vid [[vertex_id]], constant U& u [[buffer(0)]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    VO o;
    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
    float2 screen = float2(p.x, 1.0 - p.y);
    o.uv = screen * u.fill.xy + u.fill.zw;
    return o;
}

static float3 srgbToLinear(float3 c) {
    return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045);
}

static float3 toDisplay(float3 linear, texture3d<float> lut, constant U& u) {
    constexpr sampler lin(filter::linear, address::clamp_to_edge);
    float3 k = clamp((log2(max(linear, 1e-7)) - u.lutLo) / (u.lutHi - u.lutLo), 0.0, 1.0);
    return lut.sample(lin, (k * 63.0 + 0.5) / 64.0).rgb;
}

static float3 shade(float2 uv, texture2d<float> base, texture2d<float> light, texture2d<float> gloss,
                    texture2d<float> tint, texture2d<float> uvid, texture2d<float> mask,
                    texture2d_array<float> atlas, texture3d<float> lut, constant U& u) {
    constexpr sampler lin(filter::linear, address::clamp_to_edge);
    constexpr sampler near(filter::nearest, address::clamp_to_edge);
    float3 col = base.sample(lin, uv).rgb;
    // Recolour: every pixel's light is scaled by r (more where the lamp lights it).
    float4 tq = tint.sample(lin, uv);
    float3 r = u.grade.rgb * (1.0 + (u.lamp.rgb - 1.0) * tq.a);
    if (any(abs(r - 1.0) > 0.002)) {
        // Applied as a difference so an unchanged room stays exactly Blender's image.
        float3 P = exp2(mix(float3(-12.0), float3(4.0), tq.rgb));
        col = clamp(col + toDisplay(P * r, lut, u) - toDisplay(P, lut, u), 0.0, 1.0);
    }
    float2 c = (uv - u.crop.xy) / u.crop.zw;
    if (c.x < 0.0 || c.y < 0.0 || c.x > 1.0 || c.y > 1.0) return col;
    float m = mask.sample(lin, c).r;
    if (m < 0.004) return col;
    float mn = max(mask.sample(near, c).r, 0.02);
    float3 d = uvid.sample(near, c).rgb;
    float idf = d.z / mn * 255.0;
    uint id = uint(clamp(round(idf), 0.0, 63.0));
    // Smooth UVs (so art is sharp at screen resolution) wherever all neighbouring samples are the same surface.
    float3 dl = uvid.sample(lin, c).rgb;
    float ml = max(m, 0.02);
    float2 t = abs(dl.z / ml * 255.0 - idf) < 0.15 ? dl.xy / ml : d.xy / mn;
    t = clamp(t, 0.0, 1.0);
    if (id == 1) {
        float s = sin(u.angle), co = cos(u.angle);
        float2 q = t - 0.5;
        t = float2(co * q.x - s * q.y, s * q.x + co * q.y) + 0.5;
    }
    constexpr sampler artS(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(8));
    float3 art = srgbToLinear(atlas.sample(artS, float2(t.x, 1.0 - t.y), id).rgb);
    float3 L = exp2(mix(float3(u.logLo), float3(u.logHi), light.sample(lin, c).rgb));
    float3 G = exp2(mix(float3(u.logLo), float3(u.logHi), gloss.sample(lin, c).rgb));
    float3 disp = toDisplay((L * art + G) * r, lut, u);
    return mix(col, disp, clamp(m, 0.0, 1.0));
}

fragment float4 frag(VO in [[stage_in]], constant U& u [[buffer(0)]],
                     texture2d<float> baseA [[texture(0)]], texture2d<float> lightA [[texture(1)]],
                     texture2d<float> glossA [[texture(2)]], texture2d<float> baseB [[texture(3)]],
                     texture2d<float> lightB [[texture(4)]], texture2d<float> glossB [[texture(5)]],
                     texture2d<float> uvid [[texture(6)]], texture2d<float> mask [[texture(7)]],
                     texture2d_array<float> atlas [[texture(8)]], texture3d<float> lut [[texture(9)]],
                     texture2d<float> tintA [[texture(10)]], texture2d<float> tintB [[texture(11)]]) {
    float3 a = shade(in.uv, baseA, lightA, glossA, tintA, uvid, mask, atlas, lut, u);
    if (u.fade > 0.001) {
        float3 b = shade(in.uv, baseB, lightB, glossB, tintB, uvid, mask, atlas, lut, u);
        a = mix(a, b, u.fade);
    }
    return float4(a, 1.0);
}
"""

struct PlateUniforms {
    var crop: SIMD4<Float>
    var fill: SIMD4<Float>
    var angle: Float
    var fade: Float
    var logLo: Float
    var logHi: Float
    var lutLo: Float
    var lutHi: Float
    var pad: SIMD2<Float> = .zero
    var lamp: SIMD4<Float> = SIMD4(1, 1, 1, 1)
    var grade: SIMD4<Float> = SIMD4(1, 1, 1, 1)
}

/// Draws the rendered room with live album art.
final class PlateRenderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    let assets: PlateAssets
    let atlas: MTLTexture
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState

    var current: PlateAssets.ModeSet
    private var next: PlateAssets.ModeSet?
    private var fadeStart: Date?
    var labelAngle: () -> Double = { 0 }

    /// The room's mood: light multipliers, eased over a couple of seconds when they change.
    struct Mood: Equatable {
        var lamp = SIMD3<Float>(1, 1, 1)
        var grade = SIMD3<Float>(1, 1, 1)
        static let neutral = Mood()
    }
    private var moodFrom = Mood.neutral
    private var moodTo = Mood.neutral
    private var moodStart: Date?
    private let moodDuration = 2.2

    func setMood(_ mood: Mood, animated: Bool = true) {
        guard mood != moodTo else { return }
        moodFrom = animated ? currentMood(Date()) : mood
        moodTo = mood
        moodStart = animated ? Date() : nil
    }

    private func currentMood(_ now: Date) -> Mood {
        guard let start = moodStart else { return moodTo }
        let t = Float(min(1, now.timeIntervalSince(start) / moodDuration))
        let e = t * t * (3 - 2 * t)
        return Mood(lamp: moodFrom.lamp + (moodTo.lamp - moodFrom.lamp) * e,
                    grade: moodFrom.grade + (moodTo.grade - moodFrom.grade) * e)
    }
    var onFadeFinished: () -> Void = {}

    init?(device: MTLDevice, assets: PlateAssets, initialMode: String, pixelFormat: MTLPixelFormat) {
        self.device = device
        self.assets = assets
        guard let queue = device.makeCommandQueue(),
              let lib = try? device.makeLibrary(source: shaderSource, options: nil),
              let mode = assets.mode(initialMode) ?? assets.mode("night") else { return nil }
        self.queue = queue
        current = mode
        let pd = MTLRenderPipelineDescriptor()
        pd.vertexFunction = lib.makeFunction(name: "vtx")
        pd.fragmentFunction = lib.makeFunction(name: "frag")
        pd.colorAttachments[0].pixelFormat = pixelFormat
        guard let p = try? device.makeRenderPipelineState(descriptor: pd) else { return nil }
        pipeline = p

        let ad = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 512, height: 512, mipmapped: true)
        ad.textureType = .type2DArray
        ad.arrayLength = Slot.count
        ad.usage = .shaderRead
        guard let atlas = device.makeTexture(descriptor: ad) else { return nil }
        self.atlas = atlas
        super.init()
    }

    var isFading: Bool { next != nil || moodStart != nil }

    func crossfade(to mode: String) {
        guard let set = assets.mode(mode), set.base !== current.base else { return }
        next = set
        fadeStart = Date()
    }

    /// Replace one slot's artwork (512x512 RGBA8, sRGB).
    func setSlot(_ slot: Int, pixels: Data) {
        guard slot >= 0, slot < Slot.count, pixels.count == 512 * 512 * 4 else { return }
        pixels.withUnsafeBytes {
            atlas.replace(region: MTLRegionMake2D(0, 0, 512, 512), mipmapLevel: 0, slice: slot,
                          withBytes: $0.baseAddress!, bytesPerRow: 512 * 4, bytesPerImage: 512 * 512 * 4)
        }
        atlasDirty = true
    }

    /// Maps a view point (top-left origin, in points) to image pixels, using aspect-fill.
    func imagePoint(_ p: CGPoint, viewSize: CGSize) -> (Int, Int) {
        let f = fill(viewSize)
        let u = Double(p.x / viewSize.width) * Double(f.x) + Double(f.z)
        let v = Double(p.y / viewSize.height) * Double(f.y) + Double(f.w)
        return (Int(u * Double(assets.meta.width)), Int(v * Double(assets.meta.height)))
    }

    private func fill(_ size: CGSize) -> SIMD4<Float> {
        let imageAspect = Float(assets.meta.width) / Float(assets.meta.height)
        let viewAspect = Float(max(size.width, 1) / max(size.height, 1))
        if viewAspect > imageAspect {
            let s = imageAspect / viewAspect          // crop top and bottom
            return SIMD4(1, s, 0, (1 - s) / 2)
        } else {
            let s = viewAspect / imageAspect          // crop the sides
            return SIMD4(s, 1, (1 - s) / 2, 0)
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    private var atlasDirty = true
    private(set) var drawCount = 0
    private(set) var missedDrawables = 0

    func draw(in view: MTKView) {
        drawCount += 1
        var fade: Float = 0
        if let start = moodStart, Date().timeIntervalSince(start) >= moodDuration {
            moodStart = nil
            if next == nil { onFadeFinished() }
        }
        if let start = fadeStart, let n = next {
            let t = Float(Date().timeIntervalSince(start) / 1.4)
            if t >= 1 {
                current = n
                next = nil
                fadeStart = nil
                assets.keepOnly(Set(assets.loadedNames(for: current)))
                onFadeFinished()
            } else {
                fade = t * t * (3 - 2 * t)
            }
        }
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cmd = queue.makeCommandBuffer() else { missedDrawables += 1; return }
        encode(cmd, pass: pass, size: view.bounds.size, fade: fade)
        cmd.present(drawable)
        cmd.commit()
    }

    private func encode(_ cmd: MTLCommandBuffer, pass: MTLRenderPassDescriptor, size: CGSize, fade: Float) {
        if atlasDirty, let blit = cmd.makeBlitCommandEncoder() {
            // Smaller copies of the art, so thin spines and distant covers don't shimmer.
            blit.generateMipmaps(for: atlas)
            blit.endEncoding()
            atlasDirty = false
        }
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        let m = assets.meta
        var u = PlateUniforms(
            crop: SIMD4(Float(m.crop[0]) / Float(m.width), Float(m.crop[1]) / Float(m.height),
                        Float(m.crop[2]) / Float(m.width), Float(m.crop[3]) / Float(m.height)),
            fill: fill(size),
            angle: Float(labelAngle() * .pi / 180),
            fade: fade,
            logLo: m.log[0], logHi: m.log[1], lutLo: m.lut.lo, lutHi: m.lut.hi)
        let mood = currentMood(Date())
        u.lamp = SIMD4(mood.lamp, 1)
        u.grade = SIMD4(mood.grade, 1)
        let b = next ?? current
        enc.setRenderPipelineState(pipeline)
        enc.setVertexBytes(&u, length: MemoryLayout<PlateUniforms>.stride, index: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<PlateUniforms>.stride, index: 0)
        let textures: [MTLTexture] = [current.base, current.light, current.gloss, b.base, b.light, b.gloss,
                                      assets.uvid, assets.mask, atlas, assets.lut, current.tint, b.tint]
        for (i, t) in textures.enumerated() { enc.setFragmentTexture(t, index: i) }
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }

    /// Renders one frame off screen (used by `--room-snapshot`). Needs a .bgra8Unorm pipeline.
    func snapshot(width: Int, height: Int) -> CGImage? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .managed
        guard let tex = device.makeTexture(descriptor: d), let cmd = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = tex
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        encode(cmd, pass: pass, size: CGSize(width: width, height: height), fade: 0)
        if let blit = cmd.makeBlitCommandEncoder() { blit.synchronize(resource: tex); blit.endEncoding() }
        cmd.commit()
        cmd.waitUntilCompleted()
        var px = [UInt8](repeating: 0, count: width * height * 4)
        tex.getBytes(&px, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        return px.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)?.makeImage()
        }
    }
}

// MARK: - Slot artwork

enum SlotArt {
    static let size = 512

    static func render(_ draw: (CGContext) -> Void) -> Data {
        var data = Data(count: size * size * 4)
        data.withUnsafeMutableBytes { ptr in
            let ctx = CGContext(data: ptr.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.interpolationQuality = .high
            // Flip so (0,0) is the top-left, like an image.
            ctx.translateBy(x: 0, y: CGFloat(size))
            ctx.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            draw(ctx)
            NSGraphicsContext.restoreGraphicsState()
        }
        return data
    }

    static func cover(_ image: NSImage) -> Data {
        render { _ in
            image.draw(in: NSRect(x: 0, y: 0, width: size, height: size), from: .zero, operation: .copy,
                       fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        }
    }

    /// Plain kraft-paper sleeve with a die-cut hole (when there's no album for this spot).
    static func blankSleeve(tone: Int = 0) -> Data {
        let tones: [NSColor] = [NSColor(red: 0.78, green: 0.66, blue: 0.50, alpha: 1),
                                NSColor(white: 0.90, alpha: 1), NSColor(white: 0.12, alpha: 1)]
        return render { ctx in
            tones[tone % tones.count].setFill()
            NSRect(x: 0, y: 0, width: size, height: size).fill()
            let r: CGFloat = 92
            ctx.setFillColor(NSColor(white: 0.05, alpha: 1).cgColor)
            ctx.fillEllipse(in: CGRect(x: 256 - r, y: 256 - r, width: r * 2, height: r * 2))
            ctx.setFillColor(NSColor(red: 0.8, green: 0.3, blue: 0.2, alpha: 1).cgColor)
            ctx.fillEllipse(in: CGRect(x: 256 - 40, y: 256 - 40, width: 80, height: 80))
        }
    }

    /// Record label when nothing is playing.
    static func defaultLabel() -> Data {
        render { ctx in
            NSColor(red: 0.86, green: 0.36, blue: 0.20, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: size, height: size).fill()
            let p = NSMutableParagraphStyle()
            p.alignment = .center
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 54, weight: .heavy),
                                                    .foregroundColor: NSColor(white: 1, alpha: 0.9), .paragraphStyle: p, .kern: 6]
            NSAttributedString(string: "PLATTER", attributes: a).draw(in: NSRect(x: 0, y: 130, width: size, height: 80))
            let b: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 30, weight: .semibold),
                                                    .foregroundColor: NSColor(white: 1, alpha: 0.75), .paragraphStyle: p]
            NSAttributedString(string: "33⅓", attributes: b).draw(in: NSRect(x: 0, y: 330, width: size, height: 50))
        }
    }

    /// The printed card next to the turntable that says what's playing.
    static func card(title: String?, artist: String?, album: String?, playing: Bool) -> Data {
        render { ctx in
            NSColor(red: 0.95, green: 0.93, blue: 0.88, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: size, height: size).fill()
            // The card is 102 x 70 mm, so draw on a 512 x 351 page and stretch it to the square texture.
            ctx.scaleBy(x: 1, y: 512.0 / 351.0)
            let left = NSMutableParagraphStyle()
            left.alignment = .left
            left.lineBreakMode = .byTruncatingTail
            let ink = NSColor(white: 0.12, alpha: 1)
            let head: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 22, weight: .semibold),
                                                       .foregroundColor: NSColor(white: 0.45, alpha: 1), .kern: 5]
            NSAttributedString(string: playing ? "NOW PLAYING" : (title == nil ? "PLATTER" : "PAUSED"), attributes: head)
                .draw(at: NSPoint(x: 34, y: 34))
            ctx.setFillColor(NSColor(white: 0.2, alpha: 0.6).cgColor)
            ctx.fill(CGRect(x: 34, y: 72, width: 60, height: 2))
            let serif = NSFont(name: "Baskerville-SemiBold", size: 50) ?? NSFont.systemFont(ofSize: 46, weight: .semibold)
            let t: [NSAttributedString.Key: Any] = [.font: serif, .foregroundColor: ink, .paragraphStyle: left]
            NSAttributedString(string: title ?? "Nothing playing", attributes: t)
                .draw(with: NSRect(x: 34, y: 92, width: 450, height: 130), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            let sub: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 25, weight: .regular),
                                                      .foregroundColor: NSColor(white: 0.3, alpha: 1), .paragraphStyle: left]
            let line = [artist, album].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
            NSAttributedString(string: line.isEmpty ? "Play something in Spotify" : line, attributes: sub)
                .draw(with: NSRect(x: 34, y: 262, width: 450, height: 60), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    static func spine(color: NSColor) -> Data {
        render { ctx in
            color.setFill()
            NSRect(x: 0, y: 0, width: size, height: size).fill()
            // A lighter strip where the printed title would be.
            ctx.setFillColor(NSColor(white: color.brightnessComponentSafe > 0.55 ? 0.1 : 0.95, alpha: 0.35).cgColor)
            ctx.fill(CGRect(x: 200, y: 40, width: 110, height: 300))
        }
    }
}

extension NSColor {
    var brightnessComponentSafe: CGFloat { (usingColorSpace(.sRGB) ?? self).brightnessComponent }
}
