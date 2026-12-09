import AppKit
import Metal
import MetalKit
import ImageIO

/// Slot ids baked into the render (see render/build_scene.py).
enum Slot {
    static let label = 1, sleeve = 2, card = 3
    static let bearFace = 4, bearMuzzle = 5
    static let faces = [10, 11]
    static let stack = [13, 14, 15]          // 13 is the top of the pile
    static let spines = Array(20..<56)
    static let count = 64
}

enum ClickTarget: Int { case none = 0, turntable = 1, lamp = 2, shelf = 3, vase = 4, bear = 5 }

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
    /// A region rendered again at higher density, e.g. the turntable without its arm.
    struct Layer: Decodable { let rect: [Double]; let width: Int; let height: Int; let modes: [String] }
    /// A cut-out the app moves in perspective, e.g. the tonearm at one angle.
    struct Sprite: Decodable { let rect: [Double]; let yaw: Double; let width: Int; let height: Int; let modes: [String] }
    struct Arm: Decodable {
        let pivot: [Double]; let length: Double; let rest: Double; let lead: Double; let end: Double
        let lift: Double; let center: [Double]; let rLead: Double; let rEnd: Double
    }
    struct Lid: Decodable { let hinge: [Double]; let open: Double; let angles: [Double]; let planeZ: Double }
    struct Style: Decodable { let turntable: [[Double]]; let arm: Arm; let lid: Lid? }
    struct Geometry: Decodable {
        let P: [[Double]]; let turntable: [[Double]]; let arm: Arm; let styles: [String: Style]?
        /// Where butterflies can land: world points by what they are on (lamp, tt_modern, vase_rose, entry …).
        let perches: [String: [[Double]]]?
    }
    let width: Int
    let height: Int
    let crop: [Int]
    let log: [Float]
    let lut: Lut
    let layers: [String: Layer]?
    let sprites: [String: Sprite]?
    let geometry: Geometry?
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
    /// The image layers of one lighting mode (and of the turntable patch and arm in that mode).
    struct ModeSet {
        let name: String
        let base: MTLTexture; let light: MTLTexture; let gloss: MTLTexture; let tint: MTLTexture
        var patch: [MTLTexture]?           // base, light, gloss, tint of the turntable patch
        var sprites: [(color: MTLTexture, aS: MTLTexture)] = []   // same order as `armSprites`
        var lid: [(color: MTLTexture, aS: MTLTexture)] = []       // same order as `lidSprites`
    }

    /// Data of the turntable patch that doesn't depend on the lighting.
    struct Patch {
        let name: String
        let rect: [Double]
        let uvid: MTLTexture
        let mask: MTLTexture
        let uvidCPU: RawImage
        let maskCPU: RawImage
        let clickCPU: RawImage
    }

    let folder: URL
    let meta: PlateMeta
    let uvid: MTLTexture
    let mask: MTLTexture
    let lut: MTLTexture
    /// 1x1 texture bound wherever a layer is missing.
    let blank: MTLTexture
    // CPU copies for hit-testing the mouse
    private let maskCPU: RawImage
    private let uvidCPU: RawImage
    private let clickCPU: RawImage
    /// Turntable's bounding box in image pixels.
    private(set) var turntableBounds: CGRect?
    private let device: MTLDevice
    private var modes: [String: ModeSet] = [:]

    /// The turntable drawn over the room (nil: the one in the photo, with a fixed arm).
    private(set) var patch: Patch?
    /// Extra patches drawn over the room, in order (flowers, the bear in its outfit).
    private(set) var overlays: [Patch] = []
    private var overlayModes: [String: [MTLTexture]] = [:]

    /// Shows these layers (by name, e.g. "vase_tulip"); names that weren't rendered are skipped.
    func setOverlays(_ names: [String]) {
        guard names != overlays.map(\.name) else { return }
        overlays = names.compactMap { name in
            if let p = overlays.first(where: { $0.name == name }) { return p }
            return loadPatch(name)
        }
        overlayModes = overlayModes.filter { key, _ in names.contains { key.hasPrefix($0 + "|") } }
    }

    /// base, light, gloss, tint of an overlay in one lighting mode.
    func overlayTextures(_ p: Patch, mode: String) -> [MTLTexture]? {
        let key = "\(p.name)|\(mode)"
        if let t = overlayModes[key] { return t }
        guard let t = patchTextures(p.name, mode: mode) else { return nil }
        overlayModes[key] = t
        return t
    }

    private func loadPatch(_ name: String) -> Patch? {
        guard let info = meta.layers?[name] else { return nil }
        let url = { (f: String) in self.folder.appendingPathComponent(f) }
        guard let u = RawImage.load(url("\(name)_uvid.png"), bits: 16, gray: false),
              let m = RawImage.load(url("\(name)_mask.png"), bits: 8, gray: true),
              let c = RawImage.load(url("\(name)_click.png"), bits: 8, gray: true),
              let ut = u.texture(device, format: .rgba16Unorm), let mt = m.texture(device, format: .r8Unorm)
        else { return nil }
        return Patch(name: name, rect: info.rect, uvid: ut, mask: mt, uvidCPU: u, maskCPU: m, clickCPU: c)
    }

    private func patchTextures(_ name: String, mode: String) -> [MTLTexture]? {
        let f = { (kind: String) in self.folder.appendingPathComponent("\(name)_\(kind)_\(mode).png") }
        guard let pb = RawImage.load(f("base"), bits: 8, gray: false)?.texture(device, format: .rgba8Unorm),
              let pl = RawImage.load(f("light"), bits: 16, gray: false)?.texture(device, format: .rgba16Unorm),
              let pg = RawImage.load(f("gloss"), bits: 16, gray: false)?.texture(device, format: .rgba16Unorm),
              let pt = RawImage.loadStraightRGBA8(f("tint"))?.texture(device, format: .rgba8Unorm) else { return nil }
        return [pb, pl, pg, pt]
    }

    /// Arm cut-outs, sorted by angle.
    private(set) var armSprites: [(name: String, info: PlateMeta.Sprite)] = []
    /// Lid cut-outs (suitcase), sorted by opening angle.
    private(set) var lidSprites: [(name: String, info: PlateMeta.Sprite)] = []
    /// Geometry of the current turntable's arm.
    private(set) var rig: ArmRig?

    /// The packed render lives in the app bundle (Resources/Room); during development it can also be
    /// in ~/Library/Application Support/Platter/Room.
    /// Other rooms sit next to it as Room-den, Room-garden (or PLATTER_ROOM_DEN, … while developing).
    static func locate(room: String = "studio") -> URL? {
        let dir = room == "studio" ? "Room" : "Room-\(room)"
        let env = room == "studio" ? "PLATTER_ROOM" : "PLATTER_ROOM_\(room.uppercased())"
        var candidates: [URL] = []
        if let r = Bundle.main.resourceURL { candidates.append(r.appendingPathComponent(dir)) }
        candidates.append(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Platter/\(dir)"))
        if let e = ProcessInfo.processInfo.environment[env] { candidates.insert(URL(fileURLWithPath: e), at: 0) }
        return candidates.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("meta.json").path) }
    }

    /// Whether a room's images are installed.
    static func hasRoom(_ room: String) -> Bool { locate(room: room) != nil }

    init?(folder: URL, device: MTLDevice, turntable: String = "modern") {
        self.folder = folder
        self.device = device
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("meta.json")),
              let meta = try? JSONDecoder().decode(PlateMeta.self, from: data),
              let uvidRaw = RawImage.load(folder.appendingPathComponent("uvid.png"), bits: 16, gray: false),
              let maskRaw = RawImage.load(folder.appendingPathComponent("mask.png"), bits: 8, gray: true),
              let clickRaw = RawImage.load(folder.appendingPathComponent("click.png"), bits: 8, gray: true),
              let uvid = uvidRaw.texture(device, format: .rgba16Unorm),
              let mask = maskRaw.texture(device, format: .r8Unorm),
              let blank = RawImage(data: Data(count: 4), width: 1, height: 1, bytesPerRow: 4).texture(device, format: .rgba8Unorm),
              let lutData = try? Data(contentsOf: folder.appendingPathComponent("lut.bin"))
        else { return nil }
        self.meta = meta
        self.uvid = uvid
        self.mask = mask
        self.blank = blank
        maskCPU = maskRaw
        uvidCPU = uvidRaw
        clickCPU = clickRaw
        rig = ArmRig(meta: meta)
        // Where the turntable is (for placing its controls).
        var x0 = Int.max, y0 = Int.max, x1 = -1, y1 = -1
        for y in stride(from: 0, to: clickRaw.height, by: 2) {
            for x in stride(from: 0, to: clickRaw.width, by: 2) where clickRaw.data[y * clickRaw.bytesPerRow + x] == UInt8(ClickTarget.turntable.rawValue) {
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
            }
        }
        turntableBounds = x1 >= 0 ? CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0) : nil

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
        selectTurntable(turntable)
    }

    /// Picks which turntable (patch + arm) to draw. Falls back to any that was rendered.
    func selectTurntable(_ style: String) {
        modes = [:]
        patch = nil
        armSprites = []
        lidSprites = []
        let tts = (meta.layers ?? [:]).keys.filter { $0.hasPrefix("tt_") }.sorted()
        guard let layers = meta.layers, let first = tts.first else { return }
        let name = layers["tt_\(style)"] != nil ? "tt_\(style)" : first
        let info = layers[name]!
        let url = { (f: String) in self.folder.appendingPathComponent(f) }
        guard let u = RawImage.load(url("\(name)_uvid.png"), bits: 16, gray: false),
              let m = RawImage.load(url("\(name)_mask.png"), bits: 8, gray: true),
              let c = RawImage.load(url("\(name)_click.png"), bits: 8, gray: true),
              let ut = u.texture(device, format: .rgba16Unorm), let mt = m.texture(device, format: .r8Unorm)
        else { return }
        patch = Patch(name: name, rect: info.rect, uvid: ut, mask: mt, uvidCPU: u, maskCPU: m, clickCPU: c)
        // The turntable's outline on screen, from the patch's click ids.
        var x0 = Int.max, y0 = Int.max, x1 = -1, y1 = -1
        for y in stride(from: 0, to: c.height, by: 2) {
            for x in stride(from: 0, to: c.width, by: 2) where c.data[y * c.bytesPerRow + x] == UInt8(ClickTarget.turntable.rawValue) {
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
            }
        }
        if x1 >= 0 {
            let sx = info.rect[2] * Double(meta.width) / Double(c.width), sy = info.rect[3] * Double(meta.height) / Double(c.height)
            let ox = info.rect[0] * Double(meta.width), oy = info.rect[1] * Double(meta.height)
            turntableBounds = CGRect(x: ox + Double(x0) * sx, y: oy + Double(y0) * sy,
                                     width: Double(x1 - x0) * sx, height: Double(y1 - y0) * sy)
        }
        rig = ArmRig(meta: meta, style: String(name.dropFirst(3)))
        let armPrefix = "arm_" + name.dropFirst(3) + "_"
        armSprites = (meta.sprites ?? [:]).filter { $0.key.hasPrefix(armPrefix) }
            .map { (name: $0.key, info: $0.value) }
            .sorted { $0.info.yaw < $1.info.yaw }
        let lidPrefix = "lid_" + name.dropFirst(3) + "_"
        lidSprites = (meta.sprites ?? [:]).filter { $0.key.hasPrefix(lidPrefix) }
            .map { (name: $0.key, info: $0.value) }
            .sorted { $0.info.yaw < $1.info.yaw }
    }

    var turntableStyle: String? { patch.map { String($0.name.dropFirst(3)) } }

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
            .texture(device, format: .rgba8Unorm) ?? blank
        var set = ModeSet(name: name, base: base, light: light, gloss: gloss, tint: tint)
        if let p = patch {
            if let tex = patchTextures(p.name, mode: name) {
                set.patch = tex
                set.sprites = loadSprites(armSprites, mode: name)
                set.lid = loadSprites(lidSprites, mode: name)
            }
        }
        modes[name] = set
        return set
    }

    private func loadSprites(_ list: [(name: String, info: PlateMeta.Sprite)], mode: String) -> [(color: MTLTexture, aS: MTLTexture)] {
        var out: [(color: MTLTexture, aS: MTLTexture)] = []
        for s in list {
            let g = { (kind: String) in self.folder.appendingPathComponent("\(s.name)_\(kind)_\(mode).png") }
            guard let c = RawImage.load(g("color"), bits: 16, gray: false)?.texture(device, format: .rgba16Unorm),
                  let a = RawImage.load(g("as"), bits: 8, gray: false)?.texture(device, format: .rgba8Unorm)
            else { return [] }
            out.append((c, a))
        }
        return out
    }

    func keepOnly(_ names: Set<String>) {
        modes = modes.filter { names.contains($0.key) }
        overlayModes = overlayModes.filter { key, _ in names.contains(String(key.split(separator: "|").last ?? "")) }
    }
    func loadedNames(for set: ModeSet) -> [String] { modes.filter { $0.value.base === set.base }.map(\.key) }

    /// What is under a point given in image pixel coordinates (top-left origin).
    func hit(x: Int, y: Int) -> (slot: Int?, click: ClickTarget) {
        guard x >= 0, y >= 0, x < meta.width, y < meta.height else { return (nil, .none) }
        // Overlays are drawn last, so they're on top.
        for p in overlays.reversed() {
            let px = (Double(x) / Double(meta.width) - p.rect[0]) / p.rect[2]
            let py = (Double(y) / Double(meta.height) - p.rect[1]) / p.rect[3]
            if px > 0.08, py > 0.08, px < 0.92, py < 0.92 {
                let cx = Int(px * Double(p.maskCPU.width)), cy = Int(py * Double(p.maskCPU.height))
                if let slot = Self.slot(cx, cy, mask: p.maskCPU, uvid: p.uvidCPU) {
                    return (slot, slot == Slot.bearFace || slot == Slot.bearMuzzle ? .bear : .none)
                }
                let c = Int(p.clickCPU.data[cy * p.clickCPU.bytesPerRow + cx])
                if c != 0 { return (nil, ClickTarget(rawValue: c) ?? .none) }
            }
        }
        // Inside the turntable patch its own data wins (it has no arm in the way).
        if let p = patch {
            let px = (Double(x) / Double(meta.width) - p.rect[0]) / p.rect[2]
            let py = (Double(y) / Double(meta.height) - p.rect[1]) / p.rect[3]
            if px > 0.03, py > 0.03, px < 0.97, py < 0.97 {
                let cx = Int(px * Double(p.maskCPU.width)), cy = Int(py * Double(p.maskCPU.height))
                if let slot = Self.slot(cx, cy, mask: p.maskCPU, uvid: p.uvidCPU) { return (slot, .none) }
                let c = Int(p.clickCPU.data[cy * p.clickCPU.bytesPerRow + cx])
                return (nil, ClickTarget(rawValue: c) ?? .none)
            }
        }
        if let slot = Self.slot(x - meta.crop[0], y - meta.crop[1], mask: maskCPU, uvid: uvidCPU) { return (slot, .none) }
        let c = Int(clickCPU.data[y * clickCPU.bytesPerRow + x])
        return (nil, ClickTarget(rawValue: c) ?? .none)
    }

    private static func slot(_ cx: Int, _ cy: Int, mask: RawImage, uvid: RawImage) -> Int? {
        guard cx >= 0, cy >= 0, cx < mask.width, cy < mask.height else { return nil }
        let m = mask.data[cy * mask.bytesPerRow + cx]
        guard m > 128 else { return nil }
        let off = cy * uvid.bytesPerRow + cx * 8 + 4      // blue channel (16-bit)
        let b = UInt16(uvid.data[off]) | UInt16(uvid.data[off + 1]) << 8
        return Int((Double(b) / 65535 / (Double(m) / 255) * 255).rounded())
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
    float4 ttRect;   // turntable patch rect (zw = 0: none)
    float4 arm;      // x, y: weights of arm sprites 0 and 1; z > 0: draw the arm
    float3x3 m0;     // image uv -> sprite 0 uv
    float3x3 m1;
    float4 focus;    // xy centre, z radius (image uv), w how much to dim around it (zoomed in)
    float4 lid;      // x, y: weights of lid sprites; z > 0: draw the lid; w > 0: lid goes over the arm
    float3x3 m2;     // image uv -> lid sprite 0 uv
    float3x3 m3;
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

constexpr sampler lin(filter::linear, address::clamp_to_edge);
constexpr sampler near(filter::nearest, address::clamp_to_edge);

static float3 srgbToLinear(float3 c) {
    return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045);
}

static float3 toDisplay(float3 linear, texture3d<float> lut, constant U& u) {
    float3 k = clamp((log2(max(linear, 1e-7)) - u.lutLo) / (u.lutHi - u.lutLo), 0.0, 1.0);
    return lut.sample(lin, (k * 63.0 + 0.5) / 64.0).rgb;
}

static float focusDim(float2 uv, constant U& u) {
    if (u.focus.w <= 0.0) return 1.0;
    float2 d = (uv - u.focus.xy) * float2(1.6, 1.0);
    return 1.0 - u.focus.w * smoothstep(u.focus.z, u.focus.z * 2.4, length(d));
}

static float3 relight(float4 tq, constant U& u) {
    return u.grade.rgb * (1.0 + (u.lamp.rgb - 1.0) * tq.a);
}

/// One rendered layer: `full` is where base and tint sit, `dyn` where the album-surface data sits (image uv).
static float3 shade(float2 uv, float4 full, float4 dyn, texture2d<float> base, texture2d<float> light,
                    texture2d<float> gloss, texture2d<float> tint, texture2d<float> uvid, texture2d<float> mask,
                    texture2d_array<float> atlas, texture3d<float> lut, constant U& u) {
    float2 f = (uv - full.xy) / full.zw;
    float3 col = base.sample(lin, f).rgb;
    // Recolour: every pixel's light is scaled by r (more where the lamp lights it).
    float4 tq = tint.sample(lin, f);
    float3 r = relight(tq, u);
    if (any(abs(r - 1.0) > 0.002)) {
        // Applied as a difference so an unchanged room stays exactly Blender's image.
        float3 P = exp2(mix(float3(-12.0), float3(4.0), tq.rgb));
        col = clamp(col + toDisplay(P * r, lut, u) - toDisplay(P, lut, u), 0.0, 1.0);
    }
    float2 c = (uv - dyn.xy) / dyn.zw;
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

/// Adds one arm cut-out (warped to the arm's current angle) to the running sums.
static void addSprite(float2 uv, float3x3 m, float w, texture2d<float> sc, texture2d<float> sa, constant U& u,
                      thread float& a, thread float3& c, thread float& share, thread float& s) {
    if (w <= 0.0) return;
    float3 q = m * float3(uv, 1.0);
    float2 st = q.xy / q.z;
    if (q.z <= 0.0 || st.x < 0.0 || st.y < 0.0 || st.x > 1.0 || st.y > 1.0) { s += w; return; }
    float3 k = sa.sample(lin, st).rgb;
    float3 C = exp2(mix(float3(u.logLo), float3(u.logHi), sc.sample(lin, st).rgb));
    a += w * k.r;
    c += w * k.r * C;
    share += w * k.r * k.g;
    s += w * k.b * 2.0;
}

/// Two blended cut-outs of a moving part (arm or lid), with the shadow they cast on what's behind.
static float3 sprites(float2 uv, float3x3 ma, float3x3 mb, float2 w, texture2d<float> ca, texture2d<float> aa,
                      texture2d<float> cb, texture2d<float> ab, float4 tq, texture3d<float> lut, constant U& u, float3 col) {
    float a = 0.0, share = 0.0, s = 0.0;
    float3 c = float3(0.0);
    addSprite(uv, ma, w.x, ca, aa, u, a, c, share, s);
    addSprite(uv, mb, w.y, cb, ab, u, a, c, share, s);
    float3 P = exp2(mix(float3(-12.0), float3(4.0), tq.rgb));
    float3 rb = relight(tq, u);
    // The part's shadow (and faint reflection) on what's under it, in linear light.
    if (abs(s - 1.0) > 0.003) col = clamp(col + toDisplay(P * rb * s, lut, u) - toDisplay(P * rb, lut, u), 0.0, 1.0);
    if (a > 0.002) {
        float3 C = c / a;
        float4 partTint = float4(0, 0, 0, share / a);
        col = mix(col, toDisplay(C * relight(partTint, u), lut, u), clamp(a, 0.0, 1.0));
    }
    return col;
}

static float3 room(float2 uv, constant U& u,
                   texture2d<float> base, texture2d<float> light, texture2d<float> gloss, texture2d<float> tint,
                   texture2d<float> pbase, texture2d<float> plight, texture2d<float> pgloss, texture2d<float> ptint,
                   texture2d<float> uvid, texture2d<float> mask, texture2d<float> puvid, texture2d<float> pmask,
                   texture2d_array<float> atlas, texture3d<float> lut,
                   texture2d<float> sc0, texture2d<float> sa0, texture2d<float> sc1, texture2d<float> sa1,
                   texture2d<float> lc0, texture2d<float> la0, texture2d<float> lc1, texture2d<float> la1) {
    float3 col = shade(uv, float4(0, 0, 1, 1), u.crop, base, light, gloss, tint, uvid, mask, atlas, lut, u);
    float4 tq = tint.sample(lin, uv);
    if (u.ttRect.z > 0.0) {
        float2 pc = (uv - u.ttRect.xy) / u.ttRect.zw;
        if (pc.x > 0.0 && pc.y > 0.0 && pc.x < 1.0 && pc.y < 1.0) {
            float3 pcol = shade(uv, u.ttRect, u.ttRect, pbase, plight, pgloss, ptint, puvid, pmask, atlas, lut, u);
            // Blend into the photo over the patch's outer margin.
            float2 e = min(pc, 1.0 - pc) / 0.07;
            float f = smoothstep(0.0, 1.0, clamp(min(e.x, e.y), 0.0, 1.0));
            col = mix(col, pcol, f);
            tq = mix(tq, ptint.sample(lin, pc), f);
        }
    }
    bool lidOver = u.lid.w > 0.0;
    if (u.lid.z > 0.0 && !lidOver) col = sprites(uv, u.m2, u.m3, u.lid.xy, lc0, la0, lc1, la1, tq, lut, u, col);
    if (u.arm.z > 0.0) col = sprites(uv, u.m0, u.m1, u.arm.xy, sc0, sa0, sc1, sa1, tq, lut, u, col);
    if (u.lid.z > 0.0 && lidOver) col = sprites(uv, u.m2, u.m3, u.lid.xy, lc0, la0, lc1, la1, tq, lut, u, col);
    return col * focusDim(uv, u);
}

/// Overlay patches (flowers, the bear): a quad over the patch's rect, blended in at its soft edges.
vertex VO patchVtx(uint vid [[vertex_id]], constant U& u [[buffer(0)]]) {
    float2 p = float2(vid & 1, vid >> 1);                 // 0,0  1,0  0,1  1,1
    float2 img = u.ttRect.xy + p * u.ttRect.zw;
    float2 screen = (img - u.fill.zw) / u.fill.xy;        // 0..1, y down
    VO o;
    o.pos = float4(screen.x * 2.0 - 1.0, 1.0 - screen.y * 2.0, 0.0, 1.0);
    o.uv = img;
    return o;
}

fragment float4 patchFrag(VO in [[stage_in]], constant U& u [[buffer(0)]],
                          texture2d<float> baseA [[texture(0)]], texture2d<float> lightA [[texture(1)]],
                          texture2d<float> glossA [[texture(2)]], texture2d<float> tintA [[texture(3)]],
                          texture2d<float> baseB [[texture(4)]], texture2d<float> lightB [[texture(5)]],
                          texture2d<float> glossB [[texture(6)]], texture2d<float> tintB [[texture(7)]],
                          texture2d<float> uvid [[texture(8)]], texture2d<float> mask [[texture(9)]],
                          texture2d_array<float> atlas [[texture(10)]], texture3d<float> lut [[texture(11)]]) {
    float3 a = shade(in.uv, u.ttRect, u.ttRect, baseA, lightA, glossA, tintA, uvid, mask, atlas, lut, u);
    if (u.fade > 0.001) {
        float3 b = shade(in.uv, u.ttRect, u.ttRect, baseB, lightB, glossB, tintB, uvid, mask, atlas, lut, u);
        a = mix(a, b, u.fade);
    }
    float2 pc = (in.uv - u.ttRect.xy) / u.ttRect.zw;
    float2 e = min(pc, 1.0 - pc) / 0.08;
    float f = smoothstep(0.0, 1.0, clamp(min(e.x, e.y), 0.0, 1.0));
    return float4(a * focusDim(in.uv, u) * f, f);   // premultiplied
}

/// Small things drawn in perspective on top of the room (butterflies). Positions come in as homogeneous
/// image points (u·w, v·w, w), so textures stay perspective-correct across each quad.
struct SV { float3 pos; float3 uv; float4 tint; };
struct BO { float4 pos [[position]]; float3 uv; float4 tint; float2 img; };

vertex BO spriteVtx(uint vid [[vertex_id]], constant U& u [[buffer(0)]], const device SV* v [[buffer(1)]]) {
    SV s = v[vid];
    float w = s.pos.z;
    BO o;
    o.pos = float4(((s.pos.x - u.fill.z * w) / u.fill.x) * 2.0 - w, w - ((s.pos.y - u.fill.w * w) / u.fill.y) * 2.0, 0.0, w);
    o.uv = s.uv;
    o.tint = s.tint;
    o.img = s.pos.xy / w;
    return o;
}

fragment float4 spriteFrag(BO in [[stage_in]], constant U& u [[buffer(0)]], texture2d_array<float> art [[texture(0)]]) {
    constexpr sampler sm(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float4 c = art.sample(sm, in.uv.xy, uint(in.uv.z + 0.5));        // premultiplied
    float d = focusDim(in.img, u);
    return float4(c.rgb * in.tint.rgb * d, c.a * in.tint.a);
}

fragment float4 frag(VO in [[stage_in]], constant U& u [[buffer(0)]],
                     texture2d<float> baseA [[texture(0)]], texture2d<float> lightA [[texture(1)]],
                     texture2d<float> glossA [[texture(2)]], texture2d<float> baseB [[texture(3)]],
                     texture2d<float> lightB [[texture(4)]], texture2d<float> glossB [[texture(5)]],
                     texture2d<float> uvid [[texture(6)]], texture2d<float> mask [[texture(7)]],
                     texture2d_array<float> atlas [[texture(8)]], texture3d<float> lut [[texture(9)]],
                     texture2d<float> tintA [[texture(10)]], texture2d<float> tintB [[texture(11)]],
                     texture2d<float> pbaseA [[texture(12)]], texture2d<float> plightA [[texture(13)]],
                     texture2d<float> pglossA [[texture(14)]], texture2d<float> ptintA [[texture(15)]],
                     texture2d<float> pbaseB [[texture(16)]], texture2d<float> plightB [[texture(17)]],
                     texture2d<float> pglossB [[texture(18)]], texture2d<float> ptintB [[texture(19)]],
                     texture2d<float> puvid [[texture(20)]], texture2d<float> pmask [[texture(21)]],
                     texture2d<float> sc0A [[texture(22)]], texture2d<float> sa0A [[texture(23)]],
                     texture2d<float> sc1A [[texture(24)]], texture2d<float> sa1A [[texture(25)]],
                     texture2d<float> sc0B [[texture(26)]], texture2d<float> sa0B [[texture(27)]],
                     texture2d<float> sc1B [[texture(28)]], texture2d<float> sa1B [[texture(29)]],
                     texture2d<float> lc0A [[texture(30)]], texture2d<float> la0A [[texture(31)]],
                     texture2d<float> lc1A [[texture(32)]], texture2d<float> la1A [[texture(33)]],
                     texture2d<float> lc0B [[texture(34)]], texture2d<float> la0B [[texture(35)]],
                     texture2d<float> lc1B [[texture(36)]], texture2d<float> la1B [[texture(37)]]) {
    float3 a = room(in.uv, u, baseA, lightA, glossA, tintA, pbaseA, plightA, pglossA, ptintA, uvid, mask, puvid, pmask,
                    atlas, lut, sc0A, sa0A, sc1A, sa1A, lc0A, la0A, lc1A, la1A);
    if (u.fade > 0.001) {
        float3 b = room(in.uv, u, baseB, lightB, glossB, tintB, pbaseB, plightB, pglossB, ptintB, uvid, mask, puvid, pmask,
                        atlas, lut, sc0B, sa0B, sc1B, sa1B, lc0B, la0B, lc1B, la1B);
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
    var ttRect: SIMD4<Float> = .zero
    var arm: SIMD4<Float> = .zero
    var m0 = matrix_identity_float3x3
    var m1 = matrix_identity_float3x3
    var focus: SIMD4<Float> = .zero
    var lid: SIMD4<Float> = .zero
    var m2 = matrix_identity_float3x3
    var m3 = matrix_identity_float3x3
}

/// Draws the rendered room with live album art.
final class PlateRenderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    let assets: PlateAssets
    let atlas: MTLTexture
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let patchPipeline: MTLRenderPipelineState

    var current: PlateAssets.ModeSet
    private var next: PlateAssets.ModeSet?
    private var fadeStart: Date?
    var labelAngle: () -> Double = { 0 }
    /// Where the tonearm is (degrees); nil keeps it out of the picture.
    var armPose: () -> (yaw: Double, lift: Double)? = { nil }
    /// How far the lid is open (degrees); nil when this turntable has no lid.
    var lidAngle: () -> Double? = { nil }

    // Zooming in on the turntable.
    private var zoomFrom = 0.0, zoomTo = 0.0
    private var zoomStart: Date?
    private let zoomDuration = 0.75
    var isZoomed: Bool { zoomTo > 0.5 }

    func setZoomed(_ on: Bool, animated: Bool = true) {
        let target = on ? 1.0 : 0.0
        guard target != zoomTo else { return }
        zoomFrom = animated ? zoomAmount(Date()) : target
        zoomTo = target
        zoomStart = animated ? Date() : nil
    }

    private func zoomAmount(_ now: Date) -> Double {
        guard let start = zoomStart else { return zoomTo }
        let t = min(1, now.timeIntervalSince(start) / zoomDuration)
        let e = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
        return zoomFrom + (zoomTo - zoomFrom) * e
    }

    /// Centre (image uv) and scale of the close-up on the turntable.
    private var zoomTarget: (center: SIMD2<Double>, scale: Double) {
        if let r = assets.patch?.rect {
            return (SIMD2(r[0] + r[2] / 2, r[1] + r[3] * 0.47), min(2.2, 0.62 / r[2]))
        }
        if let b = assets.turntableBounds {
            return (SIMD2(Double(b.midX) / Double(assets.meta.width), Double(b.midY) / Double(assets.meta.height)), 2)
        }
        return (SIMD2(0.5, 0.5), 1)
    }

    /// The room's mood: light multipliers, eased over a couple of seconds when they change.
    struct Mood: Equatable {
        var lamp = SIMD3<Float>(1, 1, 1)
        var grade = SIMD3<Float>(1, 1, 1)
        static let neutral = Mood()
    }
    private var moodFrom = Mood.neutral
    private var moodTo = Mood.neutral
    private var moodStart: Date?
    private var moodDuration = 2.2

    /// duration: 2.2 s suits a new song fading in; switching the lamp is quicker.
    func setMood(_ mood: Mood, animated: Bool = true, duration: Double = 2.2) {
        guard mood != moodTo else { return }
        moodFrom = animated ? currentMood(Date()) : mood
        moodTo = mood
        moodStart = animated ? Date() : nil
        moodDuration = duration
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
        let qd = MTLRenderPipelineDescriptor()
        qd.vertexFunction = lib.makeFunction(name: "patchVtx")
        qd.fragmentFunction = lib.makeFunction(name: "patchFrag")
        qd.colorAttachments[0].pixelFormat = pixelFormat
        qd.colorAttachments[0].isBlendingEnabled = true
        qd.colorAttachments[0].sourceRGBBlendFactor = .one
        qd.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        qd.colorAttachments[0].sourceAlphaBlendFactor = .one
        qd.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        guard let pp = try? device.makeRenderPipelineState(descriptor: qd) else { return nil }
        patchPipeline = pp
        qd.vertexFunction = lib.makeFunction(name: "spriteVtx")
        qd.fragmentFunction = lib.makeFunction(name: "spriteFrag")
        guard let sp = try? device.makeRenderPipelineState(descriptor: qd) else { return nil }
        spritePipeline = sp

        let ad = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 512, height: 512, mipmapped: true)
        ad.textureType = .type2DArray
        ad.arrayLength = Slot.count
        ad.usage = .shaderRead
        guard let atlas = device.makeTexture(descriptor: ad) else { return nil }
        self.atlas = atlas
        super.init()
    }

    var isFading: Bool { next != nil || moodStart != nil || zoomStart != nil }

    // Butterflies (or anything else small and moving): triangles from `spriteVertices`, textured from `spriteArt`.
    private let spritePipeline: MTLRenderPipelineState
    private var spriteArt: MTLTexture?
    var spriteVertices: () -> [SpriteVertex] = { [] }

    /// Layers of premultiplied RGBA8 art, `size` square each.
    func setSpriteArt(_ layers: [Data], size: Int) {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: size, height: size, mipmapped: true)
        d.textureType = .type2DArray
        d.arrayLength = layers.count
        d.usage = .shaderRead
        guard let t = device.makeTexture(descriptor: d) else { return }
        for (i, data) in layers.enumerated() where data.count == size * size * 4 {
            data.withUnsafeBytes {
                t.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0, slice: i,
                          withBytes: $0.baseAddress!, bytesPerRow: size * 4, bytesPerImage: size * size * 4)
            }
        }
        if let cmd = queue.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: t)
            blit.endEncoding()
            cmd.commit()
        }
        spriteArt = t
    }

    private var lidRigs: [String: LidRig?] = [:]
    private func lidRig(_ style: String) -> LidRig? {
        if let r = lidRigs[style] { return r }
        let r = LidRig(meta: assets.meta, style: style)
        lidRigs[style] = r
        return r
    }

    /// Switches to another turntable (its patch, arm and lid), keeping the lighting.
    func setTurntable(_ style: String) {
        guard style != assets.turntableStyle else { return }
        let name = current.name
        assets.selectTurntable(style)
        if let m = assets.mode(name) { current = m }
        next = nil
        fadeStart = nil
    }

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

    /// The inverse: image pixels to a view point (top-left origin).
    func viewPoint(imageX x: Double, imageY y: Double, viewSize: CGSize) -> CGPoint {
        let f = fill(viewSize)
        let u = x / Double(assets.meta.width), v = y / Double(assets.meta.height)
        return CGPoint(x: (u - Double(f.z)) / Double(f.x) * viewSize.width,
                       y: (v - Double(f.w)) / Double(f.y) * viewSize.height)
    }

    private func fill(_ size: CGSize, at now: Date = Date()) -> SIMD4<Float> {
        let imageAspect = Double(assets.meta.width) / Double(assets.meta.height)
        let viewAspect = Double(max(size.width, 1) / max(size.height, 1))
        var f: SIMD4<Double>
        if viewAspect > imageAspect {
            let s = imageAspect / viewAspect          // crop top and bottom
            f = SIMD4(1, s, 0, (1 - s) / 2)
        } else {
            let s = viewAspect / imageAspect          // crop the sides
            f = SIMD4(s, 1, (1 - s) / 2, 0)
        }
        let z = zoomAmount(now)
        if z > 0 {
            // Scale about the turntable, keeping the view inside the image.
            let t = zoomTarget
            let k = 1 + (t.scale - 1) * z
            let w = f.x / k, h = f.y / k
            let cx = (f.z + f.x / 2) + (t.center.x - (f.z + f.x / 2)) * z
            let cy = (f.w + f.y / 2) + (t.center.y - (f.w + f.y / 2)) * z
            f = SIMD4(w, h, min(max(cx - w / 2, 0), 1 - w), min(max(cy - h / 2, 0), 1 - h))
        }
        return SIMD4<Float>(f)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    private var atlasDirty = true
    private(set) var drawCount = 0
    private(set) var missedDrawables = 0

    func draw(in view: MTKView) {
        drawCount += 1
        var fade: Float = 0
        if let start = zoomStart, Date().timeIntervalSince(start) >= zoomDuration {
            zoomStart = nil
            if next == nil, moodStart == nil { onFadeFinished() }
        }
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
        let blank = assets.blank
        var textures: [MTLTexture] = [current.base, current.light, current.gloss, b.base, b.light, b.gloss,
                                      assets.uvid, assets.mask, atlas, assets.lut, current.tint, b.tint]
        var spriteIdx = (0, 0)
        if let p = assets.patch, let pa = current.patch, let pb = b.patch {
            u.ttRect = SIMD4(Float(p.rect[0]), Float(p.rect[1]), Float(p.rect[2]), Float(p.rect[3]))
            textures += pa + pb + [p.uvid, p.mask]
            // The arm: blend the two cut-outs rendered nearest its angle, each warped to the exact angle.
            let sprites = assets.armSprites
            if let rig = assets.rig, let pose = armPose(), !sprites.isEmpty,
               current.sprites.count == sprites.count, b.sprites.count == sprites.count {
                let yaws = sprites.map(\.info.yaw)
                var i = 0
                while i < yaws.count - 2, pose.yaw > yaws[i + 1] { i += 1 }
                let j = min(i + 1, yaws.count - 1)
                var w1 = j == i ? 0 : (pose.yaw - yaws[i]) / (yaws[j] - yaws[i])
                w1 = min(max(w1, 0), 1)
                w1 = w1 * w1 * (3 - 2 * w1)
                spriteIdx = (i, j)
                u.arm = SIMD4(Float(1 - w1), Float(w1), 1, 0)
                u.m0 = rig.spriteMatrix(yaw: pose.yaw, lift: pose.lift, spriteYaw: yaws[i], rect: sprites[i].info.rect)
                u.m1 = rig.spriteMatrix(yaw: pose.yaw, lift: pose.lift, spriteYaw: yaws[j], rect: sprites[j].info.rect)
            }
        } else {
            textures += Array(repeating: blank, count: 10)
        }
        if u.arm.z > 0 {
            for set in [current, b] {
                textures += [set.sprites[spriteIdx.0].color, set.sprites[spriteIdx.0].aS,
                             set.sprites[spriteIdx.1].color, set.sprites[spriteIdx.1].aS]
            }
        } else {
            textures += Array(repeating: blank, count: 8)
        }
        // The lid, the same way: the two cut-outs nearest its angle, each turned about the hinge.
        let lids = assets.lidSprites
        if let style = assets.turntableStyle, let rig = lidRig(style), let angle = lidAngle(), !lids.isEmpty,
           current.lid.count == lids.count, b.lid.count == lids.count {
            let angles = lids.map(\.info.yaw)
            var i = 0
            while i < angles.count - 2, angle > angles[i + 1] { i += 1 }
            let j = min(i + 1, angles.count - 1)
            var w1 = j == i ? 0 : (angle - angles[i]) / (angles[j] - angles[i])
            w1 = min(max(w1, 0), 1)
            w1 = w1 * w1 * (3 - 2 * w1)
            // Mostly closed: the lid covers the (resting) arm. Open: the arm is in front of it.
            u.lid = SIMD4(Float(1 - w1), Float(w1), 1, angle < rig.open * 0.75 ? 1 : 0)
            u.m2 = rig.spriteMatrix(angle: angle, spriteAngle: angles[i], rect: lids[i].info.rect)
            u.m3 = rig.spriteMatrix(angle: angle, spriteAngle: angles[j], rect: lids[j].info.rect)
            for set in [current, b] {
                textures += [set.lid[i].color, set.lid[i].aS, set.lid[j].color, set.lid[j].aS]
            }
        } else {
            textures += Array(repeating: blank, count: 8)
        }
        let z = Float(zoomAmount(Date()))
        if z > 0 {
            let t = zoomTarget
            let r = Float(assets.patch.map { $0.rect[2] * 0.42 } ?? 0.15)
            u.focus = SIMD4(Float(t.center.x), Float(t.center.y), r, 0.38 * z)
        }
        enc.setRenderPipelineState(pipeline)
        enc.setVertexBytes(&u, length: MemoryLayout<PlateUniforms>.stride, index: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<PlateUniforms>.stride, index: 0)
        for (i, t) in textures.enumerated() { enc.setFragmentTexture(t, index: i) }
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        // Flowers, the bear: each its own little quad on top.
        if !assets.overlays.isEmpty {
            enc.setRenderPipelineState(patchPipeline)
            for p in assets.overlays {
                guard let ta = assets.overlayTextures(p, mode: current.name),
                      let tb = assets.overlayTextures(p, mode: b.name) else { continue }
                var v = u
                v.ttRect = SIMD4(Float(p.rect[0]), Float(p.rect[1]), Float(p.rect[2]), Float(p.rect[3]))
                enc.setVertexBytes(&v, length: MemoryLayout<PlateUniforms>.stride, index: 0)
                enc.setFragmentBytes(&v, length: MemoryLayout<PlateUniforms>.stride, index: 0)
                for (i, t) in (ta + tb + [p.uvid, p.mask, atlas, assets.lut]).enumerated() { enc.setFragmentTexture(t, index: i) }
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
        }
        let sv = spriteVertices()
        if !sv.isEmpty, let art = spriteArt,
           let buf = device.makeBuffer(bytes: sv, length: MemoryLayout<SpriteVertex>.stride * sv.count, options: .storageModeShared) {
            enc.setRenderPipelineState(spritePipeline)
            enc.setVertexBytes(&u, length: MemoryLayout<PlateUniforms>.stride, index: 0)
            enc.setFragmentBytes(&u, length: MemoryLayout<PlateUniforms>.stride, index: 0)
            enc.setVertexBuffer(buf, offset: 0, index: 1)
            enc.setFragmentTexture(art, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: sv.count)
        }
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
