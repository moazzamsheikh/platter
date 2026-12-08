import AppKit
import MetalKit
import SwiftUI
import Combine

/// Metal view that reports clicks and hovers (points are top-left origin, in view points).
final class RoomPlateView: MTKView {
    var onClick: ((CGPoint) -> Void)?
    var onHover: ((CGPoint?) -> Void)?
    private var lastHoverPoint = CGPoint(x: -100, y: -100)

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Keep the Metal layer at the screen's pixel density (it can start out at 0 in a borderless desktop window).
    func fixScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        layer?.contentsScale = scale
        drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        fixScale()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        fixScale()
    }

    private func topLeft(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: p.x, y: bounds.height - p.y)
    }

    override func mouseDown(with event: NSEvent) { onClick?(topLeft(event)) }

    override func mouseMoved(with event: NSEvent) {
        let p = topLeft(event)
        guard hypot(p.x - lastHoverPoint.x, p.y - lastHoverPoint.y) > 3 else { return }
        lastHoverPoint = p
        onHover?(p)
    }

    override func mouseExited(with event: NSEvent) { onHover?(nil) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func scrollWheel(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
}

/// Overlay that never steals clicks from the room underneath.
final class PassthroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
final class RoomOverlayState: ObservableObject {
    @Published var hover: (title: String, subtitle: String)?
    @Published var hoverPoint: CGPoint = .zero      // top-left origin
    @Published var showCaption = true
    @Published var message: String?
}

struct RoomOverlay: View {
    @ObservedObject var state: RoomOverlayState
    @ObservedObject var model: NowPlayingModel

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if let message = state.message {
                Text(message)
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if state.showCaption, let s = model.snapshot {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.isPlaying ? "NOW PLAYING" : "PAUSED")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(3)
                        .foregroundStyle(.white.opacity(0.6))
                    Text(s.title)
                        .font(.system(size: 26, weight: .regular, design: .serif))
                        .foregroundStyle(.white.opacity(0.95))
                    Text([s.artist, s.album].filter { !$0.isEmpty }.joined(separator: " — "))
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(.white.opacity(0.7))
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.18))
                                Capsule().fill(.white.opacity(0.75))
                                    .frame(width: g.size.width * model.progress(at: ctx.date))
                            }
                        }
                        .frame(width: 220, height: 2)
                    }
                    .padding(.top, 6)
                }
                .lineLimit(1)
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .background(RoundedRectangle(cornerRadius: 14).fill(.black.opacity(0.28)))
                .shadow(color: .black.opacity(0.5), radius: 10)
                .padding(.leading, 48)
                .padding(.bottom, 110)
                .frame(maxWidth: 560, maxHeight: .infinity, alignment: .bottomLeading)
                .transition(.opacity)
            }
            if let hover = state.hover {
                VStack(alignment: .leading, spacing: 2) {
                    Text(hover.title).font(.system(size: 13, weight: .semibold))
                    Text(hover.subtitle).font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.75)))
                .fixedSize()
                .offset(x: state.hoverPoint.x + 14, y: state.hoverPoint.y + 18)
                .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: model.snapshot?.id)
    }
}

/// Decides which album goes on which surface of the room.
@MainActor
final class RoomContent {
    private(set) var faces: [AlbumRecord?] = []
    private(set) var stack: [AlbumRecord?] = []
    private(set) var spines: [AlbumRecord?] = []
    private var spineColors: [String: NSColor] = [:]
    private var lastNowPlaying: String?
    private var lastLayout: [String] = []

    /// Fills every slot that changed.
    func update(renderer: PlateRenderer, records: [AlbumRecord], cover: (String) -> NSImage?,
                snapshot: TrackSnapshot?, coverImage: NSImage?, playing: Bool, force: Bool = false) {
        // Now playing: label, sleeve and the printed card.
        let coverID = coverImage.map { ObjectIdentifier($0).hashValue } ?? 0
        let npKey = "\(snapshot?.id ?? "-")|\(snapshot?.title ?? "")|\(playing)|\(coverID)"
        if force || npKey != lastNowPlaying {
            lastNowPlaying = npKey
            if let coverImage {
                let art = SlotArt.cover(coverImage)
                renderer.setSlot(Slot.label, pixels: art)
                renderer.setSlot(Slot.sleeve, pixels: art)
            } else {
                renderer.setSlot(Slot.label, pixels: SlotArt.defaultLabel())
                renderer.setSlot(Slot.sleeve, pixels: SlotArt.blankSleeve())
            }
            renderer.setSlot(Slot.card, pixels: SlotArt.card(title: snapshot?.title, artist: snapshot?.artist,
                                                              album: snapshot?.album, playing: playing))
        }

        let nowKey = snapshot.map { AlbumRecord.key(artist: $0.artist, album: $0.album.isEmpty ? $0.title : $0.album) }
        let recent = records.sorted { $0.lastPlayed > $1.lastPlayed }
        let others = recent.filter { $0.id != nowKey }
        let favourites = others.sorted { ($0.playCount, $0.lastPlayed) > ($1.playCount, $1.lastPlayed) }

        let newFaces = Array(favourites.prefix(Slot.faces.count))
        let rest = others.filter { r in !newFaces.contains { $0.id == r.id } }
        let newStack = Array(rest.prefix(Slot.stack.count))
        let newSpines = Array(recent.prefix(Slot.spines.count))

        func pad(_ a: [AlbumRecord], _ n: Int) -> [AlbumRecord?] {
            a.map { Optional($0) } + Array(repeating: nil, count: max(0, n - a.count))
        }
        faces = pad(newFaces, Slot.faces.count)
        stack = pad(newStack, Slot.stack.count)
        spines = pad(newSpines, Slot.spines.count)

        let all = faces + stack + spines
        let layout = all.map { r in r.map { "\($0.id)#\($0.hasCover)" } ?? "-" }
        guard force || layout != lastLayout else { return }
        let old = lastLayout
        lastLayout = layout

        let slots = Slot.faces + Slot.stack + Slot.spines
        for (i, slot) in slots.enumerated() where force || i >= old.count || old[i] != layout[i] {
            let record = all[i]
            let isSpine = i >= Slot.faces.count + Slot.stack.count
            let image = record.flatMap { cover($0.id) }
            if isSpine {
                renderer.setSlot(slot, pixels: SlotArt.spine(color: spineColor(record, image, index: i)))
            } else if let image {
                renderer.setSlot(slot, pixels: SlotArt.cover(image))
            } else {
                renderer.setSlot(slot, pixels: SlotArt.blankSleeve(tone: i))
            }
        }
    }

    private func spineColor(_ record: AlbumRecord?, _ image: NSImage?, index: Int) -> NSColor {
        guard let record else {
            // Empty slots look like plain card sleeves.
            let plain = [NSColor(red: 0.74, green: 0.63, blue: 0.48, alpha: 1), NSColor(white: 0.16, alpha: 1),
                         NSColor(white: 0.86, alpha: 1), NSColor(red: 0.62, green: 0.52, blue: 0.40, alpha: 1)]
            return plain[(index * 7) % plain.count]
        }
        if let c = spineColors[record.id] { return c }
        let color: NSColor
        if let cg = image?.cgImageValue {
            let rgb = Tex.averageColor(cg)
            color = NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
            spineColors[record.id] = color
        } else {
            let seed = record.id.unicodeScalars.reduce(UInt64(5381)) { ($0 &* 33) &+ UInt64($1.value) }
            var rnd = SeededRandom(seed)
            color = NSColor(hue: rnd.next(), saturation: 0.45, brightness: rnd.range(0.3, 0.8), alpha: 1)
        }
        return color
    }
}

/// Full-screen window that sits on the desktop and shows the rendered listening room.
@MainActor
final class RoomController {
    private let panel = DeckPanel()
    private let view: RoomPlateView
    private var renderer: PlateRenderer?
    private let content = RoomContent()
    private let overlay = RoomOverlayState()
    private let model: NowPlayingModel
    private let library: AlbumLibrary
    private let settings: Settings
    private var cancellables = Set<AnyCancellable>()
    private var lightingTimer: Timer?
    private var visible = true
    var onOpenShelf: () -> Void = {}

    init(model: NowPlayingModel, library: AlbumLibrary, settings: Settings) {
        self.model = model
        self.library = library
        self.settings = settings

        let device = MTLCreateSystemDefaultDevice()
        view = RoomPlateView(frame: .zero, device: device)
        view.colorPixelFormat = .bgra8Unorm
        view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.framebufferOnly = true
        view.autoresizingMask = [.width, .height]
        view.isPaused = true
        view.enableSetNeedsDisplay = true

        if let device, let folder = PlateAssets.locate(), let assets = PlateAssets(folder: folder, device: device),
           let r = PlateRenderer(device: device, assets: assets, initialMode: settings.lighting.plate,
                                 pixelFormat: view.colorPixelFormat) {
            renderer = r
            r.labelAngle = { [weak model] in
                MainActor.assumeIsolated { model?.spin.angle(at: Date()) ?? 0 }
            }
            r.onFadeFinished = { [weak self] in
                MainActor.assumeIsolated { self?.updateRendering() }
            }
            view.delegate = r
            Diagnostics.note(key: "room", "plates loaded from \(folder.path)")
        } else {
            overlay.message = "The room images are missing. Reinstall Platter, or switch Scene to Widget."
            Diagnostics.note(key: "room", "plates not found")
        }
        view.onClick = { [weak self] p in self?.handleClick(p) }
        view.onHover = { [weak self] p in self?.handleHover(p) }

        let overlayView = PassthroughHostingView(rootView: RoomOverlay(state: overlay, model: model))
        overlayView.autoresizingMask = [.width, .height]

        let container = NSView()
        container.addSubview(view)
        container.addSubview(overlayView)
        panel.contentView = container
        panel.backgroundColor = .black
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.fitToScreen() }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                               object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.visible = self.panel.occlusionState.contains(.visible)
                self.updateRendering()
            }
        }
        bind()

        // Troubleshooting: `notifyutil`-style ping makes the app save what the room shows right now.
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("local.platter.saveRoomSnapshot"),
                                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveSnapshot() }
        }
    }

    private func saveSnapshot() {
        guard let renderer, let img = renderer.snapshot(width: 1600, height: 1000),
              let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else { return }
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Platter/room-snapshot.png")
        try? png.write(to: url)
        let info = """
        panel \(panel.frame) level \(panel.level.rawValue) visible \(panel.isVisible) occlusion \(panel.occlusionState.rawValue)
        screen \(NSScreen.main?.frame ?? .zero) all \(NSScreen.screens.map(\.frame))
        view \(view.frame) window \(view.window != nil) drawable \(view.drawableSize) paused \(view.isPaused) setNeeds \(view.enableSetNeedsDisplay)
        layer \(String(describing: view.layer)) hidden \(view.isHidden) superview \(view.superview?.frame ?? .zero)
        draws \(renderer.drawCount) missed \(renderer.missedDrawables) animating \(model.animating)
        """
        try? info.write(to: url.deletingPathExtension().appendingPathExtension("txt"), atomically: true, encoding: .utf8)
    }

    private func bind() {
        Publishers.CombineLatest3(model.$snapshot, model.$coverImage, library.$records)
            .debounce(for: .milliseconds(150), scheduler: DispatchQueue.main)
            .sink { [weak self] _, _, _ in self?.refreshContent() }
            .store(in: &cancellables)

        model.$animating
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateRendering() }
            .store(in: &cancellables)

        settings.$lighting
            .sink { [weak self] mode in
                guard let self, let r = self.renderer else { return }
                r.crossfade(to: mode.plate)
                self.updateRendering()
            }
            .store(in: &cancellables)
        settings.$roomInteractive.sink { [weak self] in self?.applyLevel(interactive: $0) }.store(in: &cancellables)
        settings.$roomSmooth.sink { [weak self] in self?.view.preferredFramesPerSecond = $0 ? 60 : 30 }.store(in: &cancellables)
        settings.$roomMood
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshContent() }
            .store(in: &cancellables)
        settings.$roomCaption.sink { [weak self] in self?.overlay.showCaption = $0 }.store(in: &cancellables)

        // Re-check "Automatic" lighting every few minutes.
        lightingTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.settings.lighting == .auto, let r = self.renderer else { return }
                r.crossfade(to: RoomLighting.auto.plate)
                self.updateRendering()
            }
        }
    }

    private func refreshContent(force: Bool = false) {
        guard let renderer else { return }
        let mood = AlbumMood.mood(for: model.snapshot == nil ? nil : model.coverImage, setting: settings.roomMood)
        renderer.setMood(mood, animated: !force)
        updateRendering()
        content.update(renderer: renderer, records: library.records, cover: { [library] in library.cover(for: $0) },
                       snapshot: model.snapshot, coverImage: model.coverImage, playing: model.isPlaying, force: force)
        view.needsDisplay = true
    }

    func show() {
        fitToScreen()
        refreshContent(force: true)
        panel.orderFrontRegardless()
        updateRendering()
    }

    func hide() {
        panel.orderOut(nil)
        view.isPaused = true
    }

    private func fitToScreen() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        // macOS shrinks windows at the desktop level to about 98% around the centre, which leaves a strip of
        // wallpaper at the edges. Make the window a little larger than the screen so it still covers it all.
        let f = screen.frame
        panel.setFrame(f.insetBy(dx: -f.width * 0.025, dy: -f.height * 0.025), display: true)
        view.fixScale()
        view.needsDisplay = true
    }

    private func applyLevel(interactive: Bool) {
        // Interactive: just above the desktop icons (covers them) so clicks reach the room.
        // View-only: just above the wallpaper, below the icons.
        let key: CGWindowLevelKey = interactive ? .desktopIconWindow : .desktopWindow
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(key)) + 1)
        panel.ignoresMouseEvents = !interactive
    }

    /// Draw every frame only while the record spins or the lighting fades; otherwise draw on change.
    private func updateRendering() {
        let moving = model.animating || (renderer?.isFading ?? false)
        let run = visible && panel.isVisible && moving
        view.enableSetNeedsDisplay = !run
        view.isPaused = !run
        if !run { view.needsDisplay = true }
    }

    // MARK: Interaction

    private enum Target {
        case album(AlbumRecord), label, sleeve, card, turntable, lamp, shelf, emptySlot
    }

    private func target(at p: CGPoint) -> Target? {
        guard let renderer else { return nil }
        let (x, y) = renderer.imagePoint(p, viewSize: view.bounds.size)
        let hit = renderer.assets.hit(x: x, y: y)
        if let slot = hit.slot {
            switch slot {
            case Slot.label: return .label
            case Slot.sleeve: return .sleeve
            case Slot.card: return .card
            default:
                var record: AlbumRecord?
                if let i = Slot.faces.firstIndex(of: slot) { record = content.faces[safe: i] ?? nil }
                else if let i = Slot.stack.firstIndex(of: slot) { record = content.stack[safe: i] ?? nil }
                else if let i = Slot.spines.firstIndex(of: slot) { record = content.spines[safe: i] ?? nil }
                if let record { return .album(record) }
                return Slot.spines.contains(slot) ? .shelf : .emptySlot
            }
        }
        switch hit.click {
        case .turntable: return .turntable
        case .lamp: return .lamp
        case .shelf: return .shelf
        case .none: return nil
        }
    }

    private func handleClick(_ p: CGPoint) {
        switch target(at: p) {
        case .album(let r): model.play(r)
        case .label, .turntable: model.playPause()
        case .sleeve, .card: model.openPlayer()
        case .shelf: onOpenShelf()
        case .lamp: cycleLighting()
        case .emptySlot, .none: break
        }
    }

    private func cycleLighting() {
        switch settings.lighting.resolved() {
        case .night: settings.lighting = .day
        case .day: settings.lighting = .evening
        default: settings.lighting = .night
        }
    }

    private func handleHover(_ p: CGPoint?) {
        var info: (String, String)?
        if let p, let t = target(at: p) {
            let s = model.snapshot
            switch t {
            case .album(let r):
                info = (r.title, "\(r.artist) · played \(r.playCount)× — click to play")
            case .label, .turntable:
                info = (model.isPlaying ? "Pause" : "Play", s.map { "\($0.title) — \($0.artist)" } ?? "Nothing playing")
            case .sleeve, .card:
                if let s { info = (s.title, "\(s.artist) — \(s.album) · click to open \(s.source.displayName)") }
                else { info = ("Now Playing", "Play something in Spotify or Apple Music") }
            case .shelf:
                info = ("Record Shelf", "\(library.records.count) albums — click to browse")
            case .lamp:
                info = ("Lamp", "Click to change the light (now: \(settings.lighting.resolved().title))")
            case .emptySlot:
                info = ("Empty spot", "Albums you play fill the shelf")
            }
            overlay.hoverPoint = p
        }
        overlay.hover = info.map { (title: $0.0, subtitle: $0.1) }
        if info != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
