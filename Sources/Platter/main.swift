import AppKit
import SwiftUI
import Metal

let arguments = CommandLine.arguments
_ = NSApplication.shared

// Build-time helpers, used by build.sh:
//   Platter --icon <dir.iconset>          renders the app icon
//   Platter --snapshot <file.png> [style] renders a preview of the deck
if let i = arguments.firstIndex(of: "--icon"), i + 1 < arguments.count {
    MainActor.assumeIsolated { Renderer.renderIconSet(to: arguments[i + 1]) }
    exit(0)
}
if let i = arguments.firstIndex(of: "--snapshot"), i + 1 < arguments.count {
    let style = i + 2 < arguments.count ? arguments[i + 2] : "walnut"
    MainActor.assumeIsolated { Renderer.renderSnapshot(to: arguments[i + 1], style: style) }
    exit(0)
}

if let i = arguments.firstIndex(of: "--room-snapshot"), i + 1 < arguments.count {
    let lighting = i + 2 < arguments.count ? arguments[i + 2] : "night"
    MainActor.assumeIsolated { RoomPreview.render(to: arguments[i + 1], lighting: lighting) }
    exit(0)
}

if let i = arguments.firstIndex(of: "--crate-snapshot"), i + 1 < arguments.count {
    MainActor.assumeIsolated { RoomPreview.renderCrate(to: arguments[i + 1]) }
    exit(0)
}

let delegate = MainActor.assumeIsolated { AppDelegate() }
NSApplication.shared.delegate = delegate
NSApplication.shared.setActivationPolicy(.accessory)   // menu bar app, no Dock icon
NSApplication.shared.run()

@MainActor
enum Renderer {
    static func writePNG<V: View>(_ view: V, size: CGSize, scale: CGFloat, to path: String) {
        let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height))
        renderer.scale = scale
        guard let cg = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
            FileHandle.standardError.write("Failed to render \(path)\n".data(using: .utf8)!)
            exit(1)
        }
        try! png.write(to: URL(fileURLWithPath: path))
    }

    static func renderIconSet(to dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for base in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
                writePNG(AppIconView(), size: CGSize(width: 1024, height: 1024),
                         scale: CGFloat(base * scale) / 1024, to: "\(dir)/\(name)")
            }
        }
    }

    static func renderSnapshot(to path: String, style: String) {
        let settings = Settings(store: UserDefaults(suiteName: "platter.snapshot")!)
        settings.style = DeckStyle(rawValue: style) ?? .walnut
        settings.size = .large
        settings.showInfo = true
        let model = NowPlayingModel(settings: settings)
        model.setPreview(
            TrackSnapshot(source: .spotify, state: .playing, id: "preview", title: "Midnight Drive",
                          artist: "The Night Shift", album: "Neon Streets", duration: 214, position: 71,
                          artworkURL: nil),
            artwork: sampleArtwork())
        let size = Deck.windowSize(width: settings.size.width, showInfo: true)
        let view = ZStack {
            LinearGradient(colors: [Color(red: 0.16, green: 0.20, blue: 0.32), Color(red: 0.42, green: 0.30, blue: 0.45)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            DeckView(model: model, settings: settings)
        }
        writePNG(view, size: size, scale: 2, to: path)
    }

    /// A generated stand-in for album art.
    static func sampleArtwork() -> NSImage {
        let view = ZStack {
            LinearGradient(colors: [Color(red: 0.98, green: 0.36, blue: 0.45), Color(red: 0.25, green: 0.12, blue: 0.55)],
                           startPoint: .top, endPoint: .bottom)
            Circle().fill(Color(red: 1, green: 0.8, blue: 0.3)).frame(width: 260).offset(y: 40)
            VStack(spacing: 0) {
                Spacer()
                ForEach(0..<6) { i in
                    Rectangle().fill(Color(red: 0.25, green: 0.12, blue: 0.55))
                        .frame(height: CGFloat(4 + i * 3)).padding(.top, 10)
                }
            }
        }
        .frame(width: 600, height: 600)
        .clipped()
        return ImageRenderer(content: view).nsImage ?? NSImage()
    }
}

struct AppIconView: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.47, green: 0.29, blue: 0.17), Color(red: 0.24, green: 0.13, blue: 0.07)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(WoodGrain().clipShape(RoundedRectangle(cornerRadius: 185, style: .continuous)))
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.35), radius: 20, y: 12)
            RecordView(artwork: nil, R: 330)
                .shadow(color: .black.opacity(0.5), radius: 16, y: 8)
            RecordSheen(R: 330).frame(width: 660, height: 660)
        }
        .frame(width: 1024, height: 1024)
    }
}

// MARK: - Room preview (build-time check)

@MainActor
enum RoomPreview {
    static let names: [(String, String)] = [
        ("Neon Streets", "The Night Shift"), ("Paper Moons", "Ivy Hale"), ("Low Tide", "Coastal"),
        ("Afterglow", "Mira Sol"), ("Concrete Garden", "Northside"), ("Slow Motion", "Kito"),
        ("Blue Hour", "Lune"), ("Static Hearts", "Velvet Room"), ("Golden Years", "Arlo Finch"),
        ("Satellites", "Orbiter"), ("Wildflower", "June Harbor"), ("Midnight Radio", "Echo Park"),
        ("Glasshouse", "Pale Fox"), ("Copper Sky", "Desert Lines"), ("Overgrown", "Moss"),
        ("Ferris Wheel", "Carnival Kids"), ("Polaroid", "Summer Static"), ("Undertow", "Grey Atlantic"),
        ("Night Swim", "Blue Lagoon"), ("Analog", "Tape Deck"), ("Slow Burn", "Ember"), ("Daydream", "Halcyon"),
    ]

    /// Invented album covers for previews and screenshots (no real artwork).
    static func cover(_ i: Int) -> CGImage {
        var rnd = SeededRandom(UInt64(i * 31 + 5))
        let (title, artist) = names[i % names.count]
        let palettes: [[NSColor]] = [
            [NSColor(red: 0.95, green: 0.42, blue: 0.24, alpha: 1), NSColor(red: 0.16, green: 0.10, blue: 0.22, alpha: 1), NSColor(red: 0.99, green: 0.80, blue: 0.40, alpha: 1)],
            [NSColor(red: 0.10, green: 0.32, blue: 0.48, alpha: 1), NSColor(red: 0.93, green: 0.90, blue: 0.82, alpha: 1), NSColor(red: 0.90, green: 0.36, blue: 0.30, alpha: 1)],
            [NSColor(red: 0.86, green: 0.20, blue: 0.42, alpha: 1), NSColor(red: 0.08, green: 0.08, blue: 0.10, alpha: 1), NSColor(red: 0.98, green: 0.62, blue: 0.70, alpha: 1)],
            [NSColor(red: 0.20, green: 0.52, blue: 0.40, alpha: 1), NSColor(red: 0.96, green: 0.93, blue: 0.84, alpha: 1), NSColor(red: 0.95, green: 0.70, blue: 0.20, alpha: 1)],
            [NSColor(red: 0.42, green: 0.30, blue: 0.80, alpha: 1), NSColor(red: 0.98, green: 0.55, blue: 0.40, alpha: 1), NSColor(red: 0.12, green: 0.08, blue: 0.25, alpha: 1)],
            [NSColor(red: 0.92, green: 0.86, blue: 0.70, alpha: 1), NSColor(red: 0.12, green: 0.12, blue: 0.12, alpha: 1), NSColor(red: 0.80, green: 0.25, blue: 0.18, alpha: 1)],
        ]
        let pal = palettes[(i * 5 + 1) % palettes.count]
        let S: CGFloat = 512
        let art = NSImage(size: NSSize(width: S, height: S), flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            pal[0].setFill(); NSRect(x: 0, y: 0, width: S, height: S).fill()
            switch i % 5 {
            case 0:   // sunset: stripes through a sun
                pal[2].setFill()
                NSBezierPath(ovalIn: NSRect(x: 106, y: 90, width: 300, height: 300)).fill()
                pal[1].setFill()
                for k in 0..<7 { NSRect(x: 0, y: 250 + CGFloat(k) * 26, width: S, height: CGFloat(4 + k * 2)).fill() }
            case 1:   // concentric rings
                for k in (0..<9).reversed() {
                    (k % 2 == 0 ? pal[1] : pal[2]).setFill()
                    let r = CGFloat(k + 1) * 30
                    NSBezierPath(ovalIn: NSRect(x: 360 - r, y: 170 - r, width: r * 2, height: r * 2)).fill()
                }
            case 2:   // big type
                let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 150, weight: .black), .foregroundColor: pal[2], .kern: -6]
                NSAttributedString(string: String(title.prefix(4)).uppercased(), attributes: a).draw(at: NSPoint(x: 24, y: 40))
                pal[1].setFill(); NSRect(x: 0, y: 330, width: S, height: 182).fill()
            case 3:   // grid of circles
                for y in 0..<5 { for x in 0..<5 {
                    ((x + y) % 3 == 0 ? pal[2] : pal[1]).setFill()
                    let r = CGFloat(rnd.range(20, 44))
                    NSBezierPath(ovalIn: NSRect(x: 56 + CGFloat(x) * 100 - r, y: 56 + CGFloat(y) * 90 - r, width: r * 2, height: r * 2)).fill()
                } }
            default:  // diagonal colour blocks
                ctx.saveGState()
                ctx.translateBy(x: 256, y: 256); ctx.rotate(by: .pi / 5); ctx.translateBy(x: -256, y: -256)
                pal[1].setFill(); NSRect(x: -200, y: 140, width: 900, height: 120).fill()
                pal[2].setFill(); NSRect(x: -200, y: 300, width: 900, height: 60).fill()
                ctx.restoreGState()
            }
            let ink = (i % 5 == 2) ? pal[0] : pal[1].brightnessComponentSafe > 0.5 ? pal[1] : NSColor.white
            let t: [NSAttributedString.Key: Any] = [.font: NSFont(name: "Futura-Bold", size: 34) ?? NSFont.boldSystemFont(ofSize: 34), .foregroundColor: ink]
            let sub: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 20, weight: .medium), .foregroundColor: ink.withAlphaComponent(0.8), .kern: 3]
            NSAttributedString(string: title.uppercased(), attributes: t).draw(at: NSPoint(x: 32, y: 420))
            NSAttributedString(string: artist.uppercased(), attributes: sub).draw(at: NSPoint(x: 34, y: 464))
            return true
        }
        return art.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    }

    static func sampleRecords() -> [(AlbumRecord, NSImage)] {
        names.enumerated().map { i, n in
            (AlbumRecord(id: AlbumRecord.key(artist: n.1, album: n.0), title: n.0, artist: n.1, source: "spotify",
                         trackURI: "", lastTrack: "", firstPlayed: Date(), lastPlayed: Date().addingTimeInterval(Double(-i * 5400)),
                         playCount: 30 - i, hasCover: true),
             NSImage(cgImage: cover(i), size: NSSize(width: 512, height: 512)))
        }
    }

    static func renderCrate(to path: String) {
        let size = CGSize(width: 960, height: 680)
        Renderer.writePNG(CratePreview(items: Array(sampleRecords().prefix(14)),
                                       focus: Double(ProcessInfo.processInfo.environment["FOCUS"] ?? "") ?? 2, canvas: size),
                          size: size, scale: 2, to: path)
    }

    /// Composites the packed room (PLATTER_ROOM or the usual places) with sample albums.
    static func render(to path: String, lighting: String) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let folder = PlateAssets.locate(room: ProcessInfo.processInfo.environment["ROOM"] ?? "studio"),
              let assets = PlateAssets(folder: folder, device: device) else {
            FileHandle.standardError.write("room images not found\n".data(using: .utf8)!); exit(1)
        }
        let mode = RoomLighting(rawValue: lighting)?.plate ?? lighting
        guard let renderer = PlateRenderer(device: device, assets: assets, initialMode: mode, pixelFormat: .bgra8Unorm) else {
            FileHandle.standardError.write("renderer failed\n".data(using: .utf8)!); exit(1)
        }
        var records: [AlbumRecord] = []
        var covers: [String: NSImage] = [:]
        for (i, n) in names.enumerated() {
            let id = AlbumRecord.key(artist: n.1, album: n.0)
            records.append(AlbumRecord(id: id, title: n.0, artist: n.1, source: "spotify", trackURI: "", lastTrack: "",
                                       firstPlayed: Date(), lastPlayed: Date().addingTimeInterval(Double(-i * 3600)),
                                       playCount: 30 - i, hasCover: true))
            covers[id] = NSImage(cgImage: cover(i), size: NSSize(width: 512, height: 512))
        }
        let songs = ["Slow Dancing in Static", "Paper Lanterns", "Undertow", "Glass Rooms", "Last Light", "Satellite Heart"]
        let pick = Int(ProcessInfo.processInfo.environment["COVER"] ?? "") ?? 3
        let (album, artist) = names[pick % names.count]
        let snap = TrackSnapshot(source: .spotify, state: .playing, id: "x", title: songs[pick % songs.count],
                                 artist: artist, album: album, duration: 200, position: 60, artworkURL: nil)
        let now = NSImage(cgImage: cover(pick), size: NSSize(width: 512, height: 512))
        RoomContent().update(renderer: renderer, records: records, cover: { covers[$0] }, snapshot: snap,
                             coverImage: now, playing: true, force: true)
        let mood = RoomMood(rawValue: ProcessInfo.processInfo.environment["MOOD"] ?? "") ?? .off
        renderer.setMood(AlbumMood.mood(for: now, setting: mood), animated: false)
        renderer.labelAngle = { Double(ProcessInfo.processInfo.environment["ANGLE"] ?? "") ?? 0 }
        // ARM: "rest", a song position 0...1, or "yaw:<degrees>"; LIFT: degrees. ZOOM=1 for the close-up.
        let env = ProcessInfo.processInfo.environment
        if let style = env["TURNTABLE"] { renderer.setTurntable(style) }
        if let lid = env["LID"].flatMap(Double.init) { renderer.lidAngle = { lid } }
        if let rig = assets.rig {
            let arm = env["ARM"] ?? "0.3"
            let yaw = arm == "rest" ? rig.rest
                : arm.hasPrefix("yaw:") ? Double(arm.dropFirst(4)) ?? rig.rest
                : rig.yaw(forProgress: Double(arm) ?? 0.3)
            let lift = Double(env["LIFT"] ?? "") ?? 0
            renderer.armPose = { (yaw, lift) }
        }
        renderer.setZoomed(env["ZOOM"] == "1", animated: false)
        // FLOWERS=sunflower|tulip|lily|rose|none, OUTFIT=none|headphones|beanie|bowtie|sunglasses|off, BEAR=<mood>
        var overlays: [String] = []
        let flowers = env["FLOWERS"] ?? "sunflower"
        if flowers != "none" { overlays.append("vase_\(flowers)") }
        let outfit = env["OUTFIT"] ?? "headphones"
        if outfit != "off" { overlays.append("bear_\(outfit)") }
        assets.setOverlays(overlays)
        let bearMood = BearMood(rawValue: env["BEAR"] ?? "") ?? BearMood.forSong(cover: now, trackID: "x", playing: true, pausedFor: 0, hour: 12)
        renderer.setSlot(Slot.bearFace, pixels: BearArt.face(bearMood))
        renderer.setSlot(Slot.bearMuzzle, pixels: BearArt.muzzle(bearMood))
        // BUTTERFLIES=1: a few butterflies posed on the flowers, the lamp and in the air (garden room).
        let flock = ButterflyFlock()
        if env["BUTTERFLIES"] == "1" {
            flock.setScene(assets: assets, room: .garden, enabled: true)
            var keys: Set<String> = ["lamp", "stack", "stand", "shelf", "tt_\(assets.turntableStyle ?? "modern")"]
            if flowers != "none" { keys.insert("vase_\(flowers)") }
            flock.activeKeys = keys
            flock.mode = mode
            flock.poseForSnapshot()
            if env["DEBUG"] == "1" { print(flock.debugDescription) }
            renderer.setSpriteArt(ButterflyFlock.art(), size: ButterflyFlock.artSize)
            renderer.spriteVertices = { MainActor.assumeIsolated { flock.vertices() } }
        }
        let w = Int(ProcessInfo.processInfo.environment["W"] ?? "") ?? assets.meta.width
        let h = Int(ProcessInfo.processInfo.environment["H"] ?? "") ?? assets.meta.height
        let jpeg = path.hasSuffix(".jpg")
        guard let img = renderer.snapshot(width: w, height: h),
              let png = NSBitmapImageRep(cgImage: img).representation(using: jpeg ? .jpeg : .png,
                                                                     properties: jpeg ? [.compressionFactor: 0.86] : [:]) else { exit(1) }
        try! png.write(to: URL(fileURLWithPath: path))
    }
}
