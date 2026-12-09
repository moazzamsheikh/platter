import AppKit
import MetalKit
import SwiftUI
import Combine

/// Metal view that reports clicks and hovers (points are top-left origin, in view points).
final class RoomPlateView: MTKView {
    var onClick: ((CGPoint) -> Void)?
    var onHover: ((CGPoint?) -> Void)?
    /// Mouse down; return true to take the drag (e.g. the tonearm) instead of a click.
    var onPress: ((CGPoint) -> Bool)?
    var onDrag: ((CGPoint) -> Void)?
    var onRelease: ((CGPoint) -> Void)?
    private var dragging = false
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

    override func mouseDown(with event: NSEvent) {
        let p = topLeft(event)
        dragging = onPress?(p) ?? false
        if !dragging { onClick?(p) }
    }

    override func mouseDragged(with event: NSEvent) { if dragging { onDrag?(topLeft(event)) } }

    override func mouseUp(with event: NSEvent) {
        if dragging { onRelease?(topLeft(event)) }
        dragging = false
    }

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
    /// The only part that takes clicks (top-left coordinates), e.g. the transport controls.
    var interactiveRects: () -> [CGRect] = { [] }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        let p = CGPoint(x: local.x, y: isFlipped ? local.y : bounds.height - local.y)
        return interactiveRects().contains { $0.contains(p) } ? super.hitTest(point) : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class RoomOverlayState: ObservableObject {
    @Published var hover: (title: String, subtitle: String)?
    @Published var hoverPoint: CGPoint = .zero      // top-left origin
    @Published var showCaption = true
    @Published var message: String?
    /// Transport controls under the turntable (top-centre point, top-left coordinates).
    @Published var controlsAnchor: CGPoint?
    @Published var showControls = false
    @Published var zoomed = false
    var onToggleZoom: () -> Void = {}
    var hoveringControls = false
    /// Where the caption card is (top-left coordinates), so its buttons can take clicks.
    var captionFrame: CGRect?
    static let controlsSize = CGSize(width: 372, height: 64)

    var controlsRect: CGRect? {
        guard showControls, let a = controlsAnchor else { return nil }
        return CGRect(x: a.x - Self.controlsSize.width / 2, y: a.y, width: Self.controlsSize.width, height: Self.controlsSize.height)
    }

    var interactiveRects: [CGRect] { [controlsRect, showCaption ? captionFrame : nil].compactMap { $0 } }
}

/// Glass bar with previous / play-pause / next, shown when you hover the turntable.
struct TransportBar: View {
    @ObservedObject var state: RoomOverlayState
    @ObservedObject var model: NowPlayingModel

    var body: some View {
        HStack(spacing: 6) {
            button("backward.fill", size: 15) { model.previous() }
            button(model.isPlaying ? "pause.fill" : "play.fill", size: 20) { model.playPause() }
            button("forward.fill", size: 15) { model.next() }
            VStack(alignment: .leading, spacing: 1) {
                Text(model.snapshot?.title ?? "Nothing playing").font(.system(size: 12, weight: .semibold))
                Text(model.snapshot?.artist ?? "Open Spotify or Music").font(.system(size: 10)).opacity(0.7)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 6)
            button(state.zoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", size: 13) {
                state.onToggleZoom()
            }
            .help(state.zoomed ? "Back to the room" : "Look closer")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .frame(width: RoomOverlayState.controlsSize.width, height: 52)
        .background(.ultraThinMaterial.opacity(0.9), in: Capsule())
        .background(Capsule().fill(.black.opacity(0.35)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.15)))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
        .environment(\.colorScheme, .dark)
        .onHover { state.hoveringControls = $0 }
    }

    private func button(_ symbol: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size, weight: .semibold))
            .frame(width: 38, height: 38)
            .contentShape(Circle())
            .onTapGesture(perform: action)
    }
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
                    HStack(spacing: 14) {
                        captionButton("backward.fill") { model.previous() }
                        captionButton(model.isPlaying ? "pause.fill" : "play.fill") { model.playPause() }
                        captionButton("forward.fill") { model.next() }
                    }
                    .padding(.top, 4)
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
                .background(GeometryReader { g in
                    Color.clear
                        .onAppear { state.captionFrame = g.frame(in: .named("overlay")) }
                        .onChange(of: g.frame(in: .named("overlay"))) { _, f in state.captionFrame = f }
                })
                .padding(.leading, 48)
                .padding(.bottom, 110)
                .frame(maxWidth: 560, maxHeight: .infinity, alignment: .bottomLeading)
                .transition(.opacity)
            }
            if state.showControls, let a = state.controlsAnchor {
                TransportBar(state: state, model: model)
                    .position(x: a.x, y: a.y + RoomOverlayState.controlsSize.height / 2)
                    .transition(.opacity.combined(with: .offset(y: 6)))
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
        .coordinateSpace(name: "overlay")
        .animation(.easeInOut(duration: 0.3), value: model.snapshot?.id)
        .animation(.easeOut(duration: 0.2), value: state.showControls)
    }

    private func captionButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white.opacity(0.85))
            .frame(width: 26, height: 22)
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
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
    private var lampChanged = false
    private var tonearm: Tonearm?
    private var lid: LidAnimator?
    private lazy var bear = BearController { [weak self] slot, data in
        self?.renderer?.setSlot(slot, pixels: data)
        self?.view.needsDisplay = true
    }
    /// Something changed that may move the arm: keep drawing until it settles.
    private var armKick = false
    private var loadedRoom: RoomStyle?
    private let butterflies = ButterflyFlock()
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

        if !loadRoom(settings.room) && !(settings.room != .studio && loadRoom(.studio)) {
            overlay.message = "The room images are missing. Reinstall Platter, or switch Scene to Widget."
            Diagnostics.note(key: "room", "plates not found")
        }
        view.onClick = { [weak self] p in self?.handleClick(p) }
        view.onHover = { [weak self] p in self?.handleHover(p) }
        view.onPress = { [weak self] p in self?.beginArmDrag(p) ?? false }
        view.onDrag = { [weak self] p in self?.dragArm(p) }
        view.onRelease = { [weak self] p in self?.endArmDrag(p) }
        overlay.onToggleZoom = { [weak self] in self?.setZoomed(!(self?.overlay.zoomed ?? false)) }

        let overlayView = PassthroughHostingView(rootView: RoomOverlay(state: overlay, model: model))
        overlayView.interactiveRects = { [overlay] in MainActor.assumeIsolated { overlay.interactiveRects } }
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

    /// Loads a room's images and makes a renderer for them. The old renderer stays until the new one is ready.
    @discardableResult
    private func loadRoom(_ room: RoomStyle) -> Bool {
        guard let device = view.device, let folder = PlateAssets.locate(room: room.rawValue),
              let assets = PlateAssets(folder: folder, device: device, turntable: settings.turntable.rawValue),
              let r = PlateRenderer(device: device, assets: assets, initialMode: settings.lighting.plate,
                                    pixelFormat: view.colorPixelFormat) else { return false }
        r.labelAngle = { [weak model] in
            MainActor.assumeIsolated { model?.spin.angle(at: Date()) ?? 0 }
        }
        r.onFadeFinished = { [weak self] in
            MainActor.assumeIsolated { self?.updateRendering() }
        }
        r.armPose = { [weak self] in MainActor.assumeIsolated { self?.stepArm() } }
        r.lidAngle = { [weak self] in MainActor.assumeIsolated { self?.lid?.angle } }
        renderer = r
        view.delegate = r
        loadedRoom = room
        r.setSpriteArt(Self.butterflyArt, size: ButterflyFlock.artSize)
        r.spriteVertices = { [weak self] in MainActor.assumeIsolated { self?.butterflyFrame() ?? [] } }
        butterflies.activeKeys = perchKeys
        butterflies.mode = r.current.name
        butterflies.setScene(assets: assets, room: room, enabled: settings.butterflies)
        updateButterflyTimer()
        Diagnostics.note(key: "room", "plates loaded from \(folder.path)")
        return true
    }

    private static let butterflyArt = ButterflyFlock.art()
    /// Butterflies were flying at the last updateRendering (so the view is drawing every frame for them).
    private var flutter = false
    private var butterflyTimer: Timer?

    /// Where butterflies may land in the room as it is now.
    private var perchKeys: Set<String> {
        var k: Set<String> = ["lamp", "stack", "stand", "shelf", "tt_\(renderer?.assets.turntableStyle ?? settings.turntable.rawValue)"]
        if settings.flowers != .none { k.insert("vase_\(settings.flowers.rawValue)") }
        if [.none, .bowtie, .sunglasses].contains(settings.outfit) { k.insert("bear") }
        return k
    }

    /// Called for every frame the renderer draws.
    private func butterflyFrame() -> [SpriteVertex] {
        guard butterflies.active, let renderer else { return [] }
        butterflies.mode = renderer.current.name
        butterflies.lampOn = settings.lampOn
        butterflies.activeKeys = perchKeys
        butterflies.step()
        if flutter && !butterflies.isMoving {
            DispatchQueue.main.async { [weak self] in self?.updateRendering() }   // all settled: stop drawing every frame
        }
        return butterflies.vertices()
    }

    /// Butterflies decide to take off on their own: look in on them now and then.
    private func updateButterflyTimer() {
        butterflyTimer?.invalidate()
        butterflyTimer = nil
        guard butterflies.active else { return }
        butterflyTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.flutter, self.butterflies.isMoving else { return }
                self.updateRendering()
            }
        }
    }

    // MARK: Customize window previews

    /// A photo for a tile of the Customize window: the room as it is, with that option in place.
    func thumbnail(for tile: CustomizeTile) -> NSImage? {
        guard let r = renderer else { return nil }
        let layers = r.assets.meta.layers ?? [:]
        func rect(_ prefix: String) -> [Double]? {
            let rs = layers.filter { $0.key.hasPrefix(prefix) }.map(\.value.rect)
            guard !rs.isEmpty else { return nil }
            let x0 = rs.map { $0[0] }.min()!, y0 = rs.map { $0[1] }.min()!
            let x1 = rs.map { $0[0] + $0[2] }.max()!, y1 = rs.map { $0[1] + $0[3] }.max()!
            return [x0, y0, x1 - x0, y1 - y0]
        }
        let overlays = r.assets.overlays.map(\.name)
        let flowers = overlays.filter { $0.hasPrefix("vase_") }, bear = overlays.filter { $0.hasPrefix("bear_") }
        switch tile {
        case .room(let room):
            if let folder = PlateAssets.locate(room: room.rawValue) {
                for name in ["thumb_\(r.current.name).jpg", "thumb.jpg"] {
                    if let img = NSImage(contentsOf: folder.appendingPathComponent(name)) { return img }
                }
            }
            return room == loadedRoom ? previewShot(rect: [0, 0, 1, 1], width: 480, aspect: 1.6) : nil
        case .turntable(let t):
            guard let box = layers["tt_\(t.rawValue)"]?.rect else { return nil }
            return previewShot(rect: inset(box, 0.12), width: 400, aspect: 1.35, turntable: t.rawValue)
        case .flowers(let f):
            guard let box = rect("vase_") else { return nil }
            return previewShot(rect: inset(box, 0.1), width: 256, aspect: 0.8,
                               overlays: (f == .none ? [] : ["vase_\(f.rawValue)"]) + bear)
        case .outfit(let o):
            guard let box = rect("bear_") else { return nil }
            return previewShot(rect: inset(box, 0.12), width: 256, aspect: 0.8,
                               overlays: flowers + (o == .off ? [] : ["bear_\(o.rawValue)"]))
        }
    }

    private func inset(_ r: [Double], _ k: Double) -> [Double] {
        [r[0] + r[2] * k, r[1] + r[3] * k, r[2] * (1 - 2 * k), r[3] * (1 - 2 * k)]
    }

    /// Renders the room off screen with some things swapped, crops `rect` (image uv) to `aspect`, and puts it all back.
    private func previewShot(rect: [Double], width: Int, aspect: Double, turntable: String? = nil, overlays: [String]? = nil) -> NSImage? {
        guard let r = renderer else { return nil }
        let a = r.assets
        let W = Double(a.meta.width), H = Double(a.meta.height)
        // Crop box in image pixels, covering `rect` at the tile's aspect
        let rw = rect[2] * W, rh = rect[3] * H
        let bw = max(rw, rh * aspect), bh = bw / aspect
        let cx = (rect[0] + rect[2] / 2) * W, cy = (rect[1] + rect[3] / 2) * H
        let scale = min(Double(width) * 2 / bw, 8192 / W)
        let fw = Int(W * scale), fh = Int(H * scale)

        let oldStyle = a.turntableStyle, oldOverlays = a.overlays.map(\.name)
        let oldArm = r.armPose, oldLid = r.lidAngle, oldSprites = r.spriteVertices
        let zoomed = r.isZoomed
        if zoomed { r.setZoomed(false, animated: false) }
        if let turntable {
            r.setTurntable(turntable)
            if let rig = a.rig { r.armPose = { (rig.rest, 0) } }
            let lid = LidRig(meta: a.meta, style: turntable)
            r.lidAngle = { lid?.open }
        }
        if let overlays { a.setOverlays(overlays) }
        r.spriteVertices = { [] }
        defer {
            if turntable != nil, let oldStyle { r.setTurntable(oldStyle) }
            if overlays != nil { a.setOverlays(oldOverlays) }
            r.armPose = oldArm; r.lidAngle = oldLid; r.spriteVertices = oldSprites
            if zoomed { r.setZoomed(true, animated: false) }
        }
        guard let full = r.snapshot(width: fw, height: fh) else { return nil }
        let crop = CGRect(x: (cx - bw / 2) * scale, y: (cy - bh / 2) * scale, width: bw * scale, height: bh * scale)
            .intersection(CGRect(x: 0, y: 0, width: fw, height: fh))
        guard let img = full.cropping(to: crop.integral) else { return nil }
        return NSImage(cgImage: img, size: NSSize(width: crop.width / 2, height: crop.height / 2))
    }

    /// Switches rooms: new images, then everything that was drawn into the old ones again.
    private func switchRoom(_ room: RoomStyle) {
        guard room != loadedRoom, renderer != nil else { return }
        let zoomed = overlay.zoomed
        if zoomed { setZoomed(false) }
        guard loadRoom(room) else {
            overlay.message = "\(room.title) isn't installed. Download the full Platter release to get every room."
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.overlay.message = nil }
            return
        }
        if settings.turntable != room.turntable {
            settings.turntable = room.turntable      // applies itself through the binding
        } else {
            applyTurntable(settings.turntable)
        }
        applyProps(flowers: settings.flowers, outfit: settings.outfit)
        refreshContent(force: true)
        view.needsDisplay = true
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
        room \(loadedRoom?.rawValue ?? "-") visible \(visible) flutter \(flutter) butterflies \(butterflies.active) moving \(butterflies.isMoving)
        \(butterflies.debugDescription)
        """
        try? info.write(to: url.deletingPathExtension().appendingPathExtension("txt"), atomically: true, encoding: .utf8)
    }

    private func bind() {
        Publishers.CombineLatest3(model.$snapshot, model.$coverImage, library.$records)
            .debounce(for: .milliseconds(150), scheduler: DispatchQueue.main)
            .sink { [weak self] _, _, _ in self?.refreshContent() }
            .store(in: &cancellables)

        // Play, pause, seek or a new song: the arm moves.
        model.$snapshot
            .map { s in s.map { "\($0.id)|\($0.state == .playing)|\(Int($0.position / 4))" } }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.kickArm() }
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
        settings.$lampOn
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.lampChanged = true; self?.refreshContent() }
            .store(in: &cancellables)
        settings.$roomCaption.sink { [weak self] in self?.overlay.showCaption = $0 }.store(in: &cancellables)
        settings.$butterflies
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] on in
                guard let self, let r = self.renderer else { return }
                self.butterflies.setScene(assets: r.assets, room: self.loadedRoom ?? .studio, enabled: on)
                self.updateButterflyTimer()
                self.updateRendering()
            }
            .store(in: &cancellables)
        settings.$room
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.switchRoom($0) }
            .store(in: &cancellables)
        settings.$turntable
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.applyTurntable($0) }
            .store(in: &cancellables)
        Publishers.CombineLatest(settings.$flowers, settings.$outfit)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] f, o in self?.applyProps(flowers: f, outfit: o) }
            .store(in: &cancellables)

        // Re-check "Automatic" lighting every few minutes.
        lightingTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.settings.lighting == .auto, let r = self.renderer else { return }
                r.crossfade(to: RoomLighting.auto.plate)
                self.updateRendering()
            }
        }
    }

    /// Puts the chosen flowers in the vase and dresses the bear.
    private func applyProps(flowers: Flowers, outfit: CompanionOutfit) {
        guard let renderer else { return }
        var names: [String] = []
        if flowers != .none { names.append("vase_\(flowers.rawValue)") }
        if outfit != .off { names.append("bear_\(outfit.rawValue)") }
        renderer.assets.setOverlays(names)
        bear.visible = outfit != .off
        view.needsDisplay = true
    }

    private func refreshContent(force: Bool = false) {
        guard let renderer else { return }
        bear.update(cover: model.snapshot == nil ? nil : model.coverImage, trackID: model.snapshot?.id ?? "",
                    playing: model.isPlaying, force: force)
        var mood = AlbumMood.mood(for: model.snapshot == nil ? nil : model.coverImage, setting: settings.roomMood)
        if !settings.lampOn { mood.lamp = .zero }       // the lamp's own light layer, switched off
        renderer.setMood(mood, animated: !force, duration: lampChanged ? 0.7 : 2.2)
        lampChanged = false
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
        flutter = butterflies.isMoving
        let moving = model.animating || (renderer?.isFading ?? false) || armKick || flutter
        let run = visible && panel.isVisible && moving
        view.enableSetNeedsDisplay = !run
        view.isPaused = !run
        if !run { view.needsDisplay = true }
    }

    // MARK: Interaction

    private enum Target {
        case album(AlbumRecord), label, sleeve, card, turntable, record, arm, lamp, shelf, bear, vase, emptySlot
    }

    /// Advances the arm (and lid) to now; called by the renderer each frame.
    private func stepArm() -> (yaw: Double, lift: Double)? {
        guard let arm = tonearm else { return nil }
        let now = Date()
        let t = now.timeIntervalSinceReferenceDate
        lid?.step(now: t, playing: model.isPlaying)
        // With a lid, the music waits for it: the arm only moves over once the lid is up.
        let lidReady = lid?.isOpen ?? true
        let progress: Double? = model.snapshot == nil ? nil : model.progress(at: now)
        arm.step(now: t, playing: model.isPlaying && lidReady, progress: progress)
        if !arm.isMoving, !(lid?.isMoving ?? false), armKick {
            armKick = false
            DispatchQueue.main.async { [weak self] in self?.updateRendering() }
        }
        return (arm.yaw, arm.lift)
    }

    /// Puts the chosen turntable on the cabinet, with its own arm (and lid).
    private func applyTurntable(_ style: TurntableStyle) {
        guard let renderer else { return }
        renderer.setTurntable(style.rawValue)
        let assets = renderer.assets
        let name = assets.turntableStyle ?? "modern"
        if let rig = ArmRig(meta: assets.meta, style: name), !assets.armSprites.isEmpty {
            tonearm = Tonearm(rig: rig)
        } else {
            tonearm = nil
        }
        lid = LidRig(meta: assets.meta, style: name).flatMap { assets.lidSprites.isEmpty ? nil : LidAnimator(rig: $0, open: model.isPlaying) }
        kickArm()
    }

    private func kickArm() {
        butterflies.scare(prefix: "tt_")
        guard tonearm != nil else { return }
        armKick = true
        updateRendering()
    }

    // MARK: Tonearm dragging (drop the needle anywhere on the record to play from there)

    private func imagePixel(_ p: CGPoint) -> (Double, Double)? {
        guard let renderer else { return nil }
        let (x, y) = renderer.imagePoint(p, viewSize: view.bounds.size)
        return (Double(x), Double(y))
    }

    private func beginArmDrag(_ p: CGPoint) -> Bool {
        guard let arm = tonearm, let (x, y) = imagePixel(p), arm.rig.isOnArm(imageX: x, imageY: y, yaw: arm.yaw) else { return false }
        arm.dragYaw = arm.rig.yaw(pointingAt: x, y)
        overlay.hover = nil
        kickArm()
        return true
    }

    private func dragArm(_ p: CGPoint) {
        guard let arm = tonearm, let (x, y) = imagePixel(p) else { return }
        arm.dragYaw = arm.rig.yaw(pointingAt: x, y)
        kickArm()
    }

    private func endArmDrag(_ p: CGPoint) {
        guard let arm = tonearm else { return }
        let yaw = arm.dragYaw ?? arm.yaw
        arm.dragYaw = nil
        let rig = arm.rig
        if let s = model.snapshot, s.duration > 0, yaw >= rig.end - 1.5, yaw <= rig.lead + 2 {
            let progress = min(max(rig.progress(forYaw: yaw), 0), 1)
            model.seek(to: progress * s.duration, play: true)
        } else {
            model.pause()
        }
        kickArm()
    }

    /// Whether a point on the turntable is over the record (rather than the plinth).
    private func isOnRecord(_ p: CGPoint) -> Bool {
        guard let rig = tonearm?.rig ?? renderer?.assets.rig, let (x, y) = imagePixel(p) else { return true }
        let d = rig.deckPoint(imageX: x, imageY: y) + SIMD2(rig.pivot.x, rig.pivot.y) - rig.center
        return simd_length(d) < 0.155
    }

    private func setZoomed(_ on: Bool) {
        guard let renderer else { return }
        renderer.setZoomed(on)
        overlay.zoomed = on
        overlay.showControls = false
        updateRendering()
        // Put the controls under the turntable once the camera has arrived.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self else { return }
            if on { self.updateControls(onTurntable: true) }
        }
    }

    private func target(at p: CGPoint) -> Target? {
        guard let renderer else { return nil }
        let (x, y) = renderer.imagePoint(p, viewSize: view.bounds.size)
        let hit = renderer.assets.hit(x: x, y: y)
        if hit.click == .bear { return .bear }
        if let arm = tonearm, arm.rig.isOnArm(imageX: Double(x), imageY: Double(y), yaw: arm.yaw) { return .arm }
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
        case .turntable: return isOnRecord(p) ? .record : .turntable
        case .lamp: return .lamp
        case .shelf: return .shelf
        case .bear: return .bear
        case .vase: return .vase
        case .none: return nil
        }
    }

    private func handleClick(_ p: CGPoint) {
        let t = target(at: p)
        if overlay.zoomed {
            // Close up, anything but the turntable takes you back to the room.
            switch t {
            case .label, .record, .arm: model.playPause()
            case .turntable: break
            default: setZoomed(false)
            }
            return
        }
        switch t {
        case .album(let r): model.play(r)
        case .label, .record, .arm: model.playPause()
        case .turntable:
            if let lid, !lid.isOpen {
                // Closed suitcase: open it and start the music.
                lid.holdOpenUntil = Date().timeIntervalSinceReferenceDate + 30
                if !model.isPlaying { model.playPause() }
                kickArm()
            } else if tonearm == nil {
                model.playPause()
            } else {
                setZoomed(true)
            }
        case .sleeve, .card: model.openPlayer()
        case .shelf: onOpenShelf()
        case .lamp: settings.lampOn.toggle()
        case .bear: bear.poke()
        case .vase: settings.flowers = Flowers.allCases[(Flowers.allCases.firstIndex(of: settings.flowers)! + 1) % Flowers.allCases.count]
        case .emptySlot, .none: break
        }
    }

    private var hideControlsWork: DispatchWorkItem?

    /// Shows the transport bar under the turntable while the pointer is on the turntable or the bar.
    private func updateControls(onTurntable: Bool) {
        if onTurntable || overlay.zoomed {
            hideControlsWork?.cancel()
            hideControlsWork = nil
            if let r = renderer, let b = r.assets.turntableBounds {
                let p = r.viewPoint(imageX: b.midX, imageY: b.maxY, viewSize: view.bounds.size)
                overlay.controlsAnchor = CGPoint(x: p.x, y: p.y + 14)
            }
            overlay.showControls = true
        } else if overlay.showControls, hideControlsWork == nil {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.hideControlsWork = nil
                if self.overlay.hoveringControls { self.updateControls(onTurntable: false); return }
                self.overlay.showControls = false
            }
            hideControlsWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
        }
    }

    private func handleHover(_ p: CGPoint?) {
        var info: (String, String)?
        if let p, let r = renderer, butterflies.active {
            let (x, y) = r.imagePoint(p, viewSize: view.bounds.size)
            butterflies.scare(near: SIMD2(Double(x) / Double(r.assets.meta.width), Double(y) / Double(r.assets.meta.height)))
            if butterflies.isMoving { updateRendering() }
        }
        let t = p.flatMap { target(at: $0) }
        switch t {
        case .label, .turntable, .record, .arm: updateControls(onTurntable: true)
        default: updateControls(onTurntable: false)
        }
        if let p, let t {
            let s = model.snapshot
            switch t {
            case .album(let r):
                info = (r.title, "\(r.artist) · played \(r.playCount)× — click to play")
            case .label, .record:
                info = (model.isPlaying ? "Pause" : "Play", s.map { "\($0.title) — \($0.artist)" } ?? "Nothing playing")
            case .arm:
                info = ("Tonearm", "Drag it onto the record to play from there, or back to its rest to stop")
            case .turntable:
                info = overlay.zoomed ? ("Turntable", "Click the record to play or pause; click outside to go back")
                                      : ("Turntable", "Click to look closer")
            case .sleeve, .card:
                if let s { info = (s.title, "\(s.artist) — \(s.album) · click to open \(s.source.displayName)") }
                else { info = ("Now Playing", "Play something in Spotify or Apple Music") }
            case .shelf:
                info = ("Record Shelf", "\(library.records.count) albums — click to browse")
            case .lamp:
                info = ("Lamp", settings.lampOn ? "Click to switch it off" : "Click to switch it on")
            case .bear:
                info = ("Bear", "Feeling \(bear.mood.title.lowercased()) · click to say hi")
            case .vase:
                info = ("Flowers", "\(settings.flowers.title) · click for different flowers")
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
