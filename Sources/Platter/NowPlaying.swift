import AppKit
import Combine

enum PlayerSource: String {
    case spotify, music

    var bundleID: String {
        switch self {
        case .spotify: "com.spotify.client"
        case .music: "com.apple.Music"
        }
    }

    var displayName: String {
        switch self {
        case .spotify: "Spotify"
        case .music: "Apple Music"
        }
    }

    var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }
}

enum PlayState { case playing, paused }

struct TrackSnapshot: Equatable {
    var source: PlayerSource
    var state: PlayState
    var id: String
    var title: String
    var artist: String
    var album: String
    var duration: Double   // seconds
    var position: Double   // seconds
    var artworkURL: URL?

    /// Same track and state, ignoring the playhead.
    func sameExceptPosition(_ other: TrackSnapshot) -> Bool {
        var a = self, b = other
        a.position = 0; b.position = 0
        return a == b
    }
}

// MARK: - AppleScript bridge

/// Runs AppleScript on one serial background queue so the UI never blocks.
/// This is how the app reads Spotify / Music: no login and no API key needed.
final class ScriptRunner: @unchecked Sendable {
    enum Output { case text(String), data(Data), failure(code: Int) }

    private let queue = DispatchQueue(label: "platter.applescript", qos: .userInitiated)
    private var cache: [String: NSAppleScript] = [:]

    func run(_ source: String) async -> Output {
        await withCheckedContinuation { cont in
            queue.async { [self] in
                let script: NSAppleScript
                if let cached = cache[source] {
                    script = cached
                } else if let made = NSAppleScript(source: source) {
                    cache[source] = made
                    script = made
                } else {
                    cont.resume(returning: .failure(code: 0)); return
                }
                var error: NSDictionary?
                let result = script.executeAndReturnError(&error)
                if let error {
                    cont.resume(returning: .failure(code: error[NSAppleScript.errorNumber] as? Int ?? 0))
                } else if let s = result.stringValue {
                    cont.resume(returning: .text(s))
                } else {
                    cont.resume(returning: .data(result.data))
                }
            }
        }
    }
}

private enum Scripts {
    /// Shared helper: turns any AppleScript value (incl. missing value) into text.
    static let helpers = """
    on txt(v)
        try
            if v is missing value then return ""
            return v as text
        on error
            return ""
        end try
    end txt
    """

    static let spotify = helpers + """

    set sep to character id 30
    tell application id "com.spotify.client"
        set ps to (player state as text)
        if ps is "stopped" then return "stopped"
        set t to current track
        return ps & sep & my txt(name of t) & sep & my txt(artist of t) & sep & my txt(album of t) & sep & my txt(id of t) & sep & my txt((duration of t) / 1000) & sep & my txt(player position) & sep & my txt(artwork url of t)
    end tell
    """

    static let music = helpers + """

    set sep to character id 30
    tell application id "com.apple.Music"
        set ps to (player state as text)
        if ps is "stopped" then return "stopped"
        set t to current track
        set pid to ""
        try
            set pid to persistent ID of t
        end try
        return ps & sep & my txt(name of t) & sep & my txt(artist of t) & sep & my txt(album of t) & sep & pid & sep & my txt(duration of t) & sep & my txt(player position) & sep & ""
    end tell
    """

    static let musicArtwork = """
    tell application id "com.apple.Music"
        return data of artwork 1 of current track
    end tell
    """

    static func command(_ cmd: String, for source: PlayerSource) -> String {
        "tell application id \"\(source.bundleID)\" to \(cmd)"
    }
}

// MARK: - Turntable spin physics

/// Platter rotation with spin-up / spin-down, computed purely from time
/// so the view can draw any frame without mutating state.
struct SpinState {
    static let playingSpeed = 200.0   // deg/s = 33⅓ rpm
    static let acceleration = 360.0   // deg/s², ~0.55 s to reach full speed

    var refDate = Date()
    var refAngle = 0.0
    var refSpeed = 0.0
    var target = 0.0

    private var rampTime: Double { abs(target - refSpeed) / Self.acceleration }
    private var accel: Double { target >= refSpeed ? Self.acceleration : -Self.acceleration }

    func angle(at date: Date) -> Double {
        let t = max(0, date.timeIntervalSince(refDate))
        let T = rampTime
        if t < T { return refAngle + refSpeed * t + 0.5 * accel * t * t }
        return refAngle + refSpeed * T + 0.5 * accel * T * T + target * (t - T)
    }

    func speed(at date: Date) -> Double {
        let t = max(0, date.timeIntervalSince(refDate))
        return t < rampTime ? refSpeed + accel * t : target
    }

    /// Seconds from `date` until the platter reaches its target speed.
    func settleTime(from date: Date) -> Double {
        max(0, rampTime - max(0, date.timeIntervalSince(refDate)))
    }

    mutating func setTarget(_ speed: Double, at date: Date = Date()) {
        refAngle = angle(at: date).truncatingRemainder(dividingBy: 360)
        refSpeed = self.speed(at: date)
        refDate = date
        target = speed
    }
}

// MARK: - Now-playing model

@MainActor
final class NowPlayingModel: ObservableObject {
    @Published private(set) var snapshot: TrackSnapshot?
    @Published private(set) var artwork: NSImage?        // round label version
    @Published private(set) var coverImage: NSImage?     // full square album cover
    @Published private(set) var positionDate = Date()
    @Published private(set) var animating = false
    @Published private(set) var needsAutomationPermission: PlayerSource?
    @Published var windowVisible = true { didSet { updateAnimating() } }

    private(set) var spin = SpinState()

    private let settings: Settings
    private let runner = ScriptRunner()
    private var timer: Timer?
    private var refreshing = false
    private var refreshAgain = false
    private var lastSource: PlayerSource = .spotify
    private var spinningDown = false
    private var spinGeneration = 0
    private var artworkCache: [String: (cover: NSImage, label: NSImage)] = [:]
    private var observers: [NSObjectProtocol] = []

    init(settings: Settings) {
        self.settings = settings
    }

    var isPlaying: Bool { snapshot?.state == .playing }

    func position(at date: Date) -> Double {
        guard let s = snapshot else { return 0 }
        var p = s.position
        if s.state == .playing { p += date.timeIntervalSince(positionDate) }
        if s.duration > 0 { p = min(p, s.duration) }
        return max(0, p)
    }

    func progress(at date: Date) -> Double {
        guard let s = snapshot, s.duration > 0 else { return 0 }
        return position(at: date) / s.duration
    }

    // MARK: Lifecycle

    func start() {
        let dnc = DistributedNotificationCenter.default()
        for name in ["com.spotify.client.PlaybackStateChanged", "com.apple.Music.playerInfo"] {
            observers.append(dnc.addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didLaunchApplicationNotification] {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        // Light polling keeps the playhead honest; notifications handle track changes instantly.
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    func refresh() {
        if refreshing { refreshAgain = true; return }
        refreshing = true
        Task {
            var snaps: [TrackSnapshot] = []
            for source in candidateSources where source.isRunning {
                if let s = await fetch(source) { snaps.append(s) }
            }
            apply(choose(from: snaps))
            refreshing = false
            if refreshAgain { refreshAgain = false; refresh() }
        }
    }

    private var candidateSources: [PlayerSource] {
        switch settings.source {
        case .auto: [.spotify, .music]
        case .spotify: [.spotify]
        case .music: [.music]
        }
    }

    private func choose(from snaps: [TrackSnapshot]) -> TrackSnapshot? {
        snaps.first { $0.state == .playing && $0.source == lastSource }
            ?? snaps.first { $0.state == .playing }
            ?? snaps.first { $0.source == lastSource }
            ?? snaps.first
    }

    private func fetch(_ source: PlayerSource) async -> TrackSnapshot? {
        let output = await runner.run(source == .spotify ? Scripts.spotify : Scripts.music)
        switch output {
        case .failure(let code):
            if code == -1743 { needsAutomationPermission = source }   // user denied Automation
            Diagnostics.note(source, "error \(code)\(code == -1743 ? " (Automation permission denied)" : "")")
            return nil
        case .data:
            Diagnostics.note(source, "unexpected data result")
            return nil
        case .text(let text):
            if needsAutomationPermission == source { needsAutomationPermission = nil }
            Diagnostics.note(source, "ok: \(text.replacingOccurrences(of: "\u{1E}", with: " | ").prefix(160))")
            let f = text.components(separatedBy: "\u{1E}")
            guard f.count >= 8 else { return nil }
            let num = { (s: String) in Double(s.replacingOccurrences(of: ",", with: ".")) ?? 0 }
            let id = f[4].isEmpty ? "\(f[1])|\(f[2])|\(f[3])" : f[4]
            return TrackSnapshot(
                source: source,
                state: f[0] == "playing" ? .playing : .paused,
                id: id, title: f[1], artist: f[2], album: f[3],
                duration: num(f[5]), position: num(f[6]),
                artworkURL: URL(string: f[7]).flatMap { $0.scheme == nil ? nil : $0 }
            )
        }
    }

    private func apply(_ new: TrackSnapshot?) {
        let now = Date()
        let old = snapshot
        if let new { lastSource = new.source }

        // Skip tiny playhead corrections so the UI doesn't churn every poll.
        if let new, let old, new.sameExceptPosition(old), abs(position(at: now) - new.position) < 1.5 {
            return
        }
        if new?.id != old?.id || new?.source != old?.source {
            loadArtwork(for: new)
        }
        let wasPlaying = isPlaying
        snapshot = new
        positionDate = now
        if isPlaying != wasPlaying { updateSpin() }
    }

    // MARK: Spin / animation

    private func updateSpin() {
        let now = Date()
        spin.setTarget(isPlaying ? SpinState.playingSpeed : 0, at: now)
        spinGeneration += 1
        if isPlaying {
            spinningDown = false
        } else {
            spinningDown = true
            let gen = spinGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + spin.settleTime(from: now) + 0.05) { [weak self] in
                guard let self, self.spinGeneration == gen else { return }
                self.spinningDown = false
                self.updateAnimating()
            }
        }
        updateAnimating()
    }

    private func updateAnimating() {
        let value = (isPlaying || spinningDown) && windowVisible
        if animating != value { animating = value }
    }

    // MARK: Artwork

    private func loadArtwork(for snap: TrackSnapshot?) {
        guard let snap else { artwork = nil; coverImage = nil; return }
        let key = "\(snap.source.rawValue):\(snap.id)"
        if let cached = artworkCache[key] { artwork = cached.label; coverImage = cached.cover; return }
        artwork = nil
        coverImage = nil
        Task {
            var image: NSImage?
            if let url = snap.artworkURL {
                image = await Self.download(url)
            } else if snap.source == .music, case .data(let data) = await runner.run(Scripts.musicArtwork) {
                image = NSImage(data: data)
            }
            if image == nil { image = await Self.lookupITunesArtwork(artist: snap.artist, album: snap.album) }
            guard let raw = image else { return }
            let label = raw.circularLabel()
            artworkCache[key] = (raw, label)
            if artworkCache.count > 60 { artworkCache.removeAll() }
            if let current = snapshot, current.id == snap.id, current.source == snap.source {
                artwork = label
                coverImage = raw
            }
        }
    }

    private nonisolated static func download(_ url: URL) async -> NSImage? {
        guard let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        return NSImage(data: data)
    }

    /// Fallback for streamed Apple Music tracks that don't expose artwork locally.
    private nonisolated static func lookupITunesArtwork(artist: String, album: String) async -> NSImage? {
        guard !artist.isEmpty || !album.isEmpty else { return nil }
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [
            .init(name: "term", value: "\(artist) \(album)"),
            .init(name: "entity", value: "album"),
            .init(name: "limit", value: "1"),
        ]
        guard let url = c.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (json["results"] as? [[String: Any]])?.first,
              let small = first["artworkUrl100"] as? String,
              let big = URL(string: small.replacingOccurrences(of: "100x100", with: "600x600"))
        else { return nil }
        return await download(big)
    }

    // MARK: Controls

    func playPause() {
        let source = snapshot?.source ?? (settings.source == .music ? .music : .spotify)
        // Optimistic update so the record reacts instantly.
        if var s = snapshot {
            s.position = position(at: Date())
            s.state = s.state == .playing ? .paused : .playing
            snapshot = s
            positionDate = Date()
            updateSpin()
        }
        send("playpause", to: source)
    }

    /// Moves the playhead (seconds), and starts playing when `play` is set (dropping the needle on the record).
    func seek(to seconds: Double, play: Bool = false) {
        guard var s = snapshot else { return }
        let t = max(0, min(seconds, max(0, s.duration - 1)))
        s.position = t
        if play { s.state = .playing }
        snapshot = s
        positionDate = Date()
        updateSpin()
        let pos = String(format: "%.2f", t)
        send("set player position to \(pos)" + (play ? "\nplay" : ""), to: s.source, block: true)
    }

    /// Pauses (if playing) without toggling.
    func pause() {
        guard var s = snapshot, s.state == .playing else { return }
        s.position = position(at: Date())
        s.state = .paused
        snapshot = s
        positionDate = Date()
        updateSpin()
        send("pause", to: s.source)
    }

    func next() { if let s = snapshot?.source { send("next track", to: s) } }
    func previous() { if let s = snapshot?.source { send("previous track", to: s) } }

    /// Plays an album from the shelf (the track you last heard from it).
    func play(_ record: AlbumRecord) { play(uri: record.trackURI, source: record.source) }

    func play(uri rawURI: String, source sourceName: String) {
        guard !rawURI.isEmpty else { return }
        let source = PlayerSource(rawValue: sourceName) ?? .spotify
        let uri = rawURI.replacingOccurrences(of: "\"", with: "")
        switch source {
        case .spotify:
            send("play track \"\(uri)\"", to: .spotify)
        case .music:
            send("play (some track of library playlist 1 whose persistent ID is \"\(uri)\")", to: .music)
        }
    }

    func openPlayer() {
        let source = snapshot?.source ?? .spotify
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: source.bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    private func send(_ command: String, to source: PlayerSource, block: Bool = false) {
        let script = block ? "tell application id \"\(source.bundleID)\"\n\(command)\nend tell"
                           : Scripts.command(command, for: source)
        Task {
            _ = await runner.run(script)
            try? await Task.sleep(nanoseconds: 300_000_000)
            refresh()
        }
    }

    // MARK: Preview (used by --snapshot)

    func setPreview(_ snap: TrackSnapshot, artwork: NSImage?) {
        snapshot = snap
        self.artwork = artwork?.circularLabel()
        positionDate = Date()
        spin = SpinState(refDate: Date(), refAngle: 35, refSpeed: 0, target: 0)
    }
}

extension NSImage {
    /// Draws the artwork once into a round bitmap (aspect-fill), ready to use as a record label.
    func circularLabel(diameter: Int = 600) -> NSImage {
        guard size.width > 0, size.height > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: diameter, pixelsHigh: diameter,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return self }
        let rect = NSRect(x: 0, y: 0, width: diameter, height: diameter)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        NSBezierPath(ovalIn: rect).addClip()
        let scale = max(rect.width / size.width, rect.height / size.height)
        let w = size.width * scale, h = size.height * scale
        draw(in: NSRect(x: (rect.width - w) / 2, y: (rect.height - h) / 2, width: w, height: h))
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: rect.size)
        out.addRepresentation(rep)
        return out
    }
}

/// Writes the last result of talking to each player to
/// ~/Library/Application Support/Platter/status.txt, to help with troubleshooting.
enum Diagnostics {
    private static var last: [String: String] = [:]
    private static let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Platter/status.txt")

    @MainActor static func note(_ source: PlayerSource, _ message: String) { note(key: source.rawValue, message) }

    @MainActor static func note(key: String, _ message: String) {
        guard last[key] != message else { return }
        last[key] = message
        let text = last.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
        try? "\(Date())\n\(text)\n".write(to: url, atomically: true, encoding: .utf8)
    }
}
