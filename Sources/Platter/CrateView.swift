import AppKit
import SwiftUI

/// Flip through your albums like a record crate: the chosen sleeve stands at the front,
/// the rest recede behind it with their titles showing along the top edge.
struct CrateView: View {
    @ObservedObject var library: AlbumLibrary
    @ObservedObject var model: NowPlayingModel
    let items: [AlbumRecord]
    @State private var pos: Double = 0          // index of the front sleeve (fractional while scrolling)
    @State private var scrollMonitor: Any?
    @State private var settleWork: DispatchWorkItem?
    @FocusState private var hasFocus: Bool

    private var index: Int { items.isEmpty ? 0 : min(max(Int(pos.rounded()), 0), items.count - 1) }

    var body: some View {
        GeometryReader { geo in
            let current = items.isEmpty ? nil : items[index]
            ZStack {
                CrateBackdrop(cover: current.flatMap { library.cover(for: $0.id) })
                CrateStage(items: items.map { ($0, library.cover(for: $0.id)) }, pos: pos, canvas: geo.size,
                           playingID: model.isPlaying ? currentID : nil) { i in
                    if i == index { model.play(items[i]) } else { go(to: Double(i)) }
                }
                if let current {
                    CrateInfo(record: current, isCurrent: current.id == currentID, playing: model.isPlaying,
                              position: "\(index + 1) of \(items.count)") { model.play(current) }
                        .frame(width: max(220, geo.size.width * 0.3))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .padding(28)
                }
            }
            .contentShape(Rectangle())
            .focusable()
            .focusEffectDisabled()
            .focused($hasFocus)
            .onKeyPress(.upArrow) { go(to: Double(index + 1)); return .handled }
            .onKeyPress(.rightArrow) { go(to: Double(index + 1)); return .handled }
            .onKeyPress(.downArrow) { go(to: Double(index - 1)); return .handled }
            .onKeyPress(.leftArrow) { go(to: Double(index - 1)); return .handled }
            .onKeyPress(.return) { if let current { model.play(current) }; return .handled }
            .onAppear {
                hasFocus = true
                pos = Double(items.firstIndex { $0.id == currentID } ?? 0)
                startScrollMonitor()
            }
            .onDisappear {
                if let m = scrollMonitor { NSEvent.removeMonitor(m) }
                scrollMonitor = nil
            }
        }
    }

    private var currentID: String? {
        model.snapshot.map { AlbumRecord.key(artist: $0.artist, album: $0.album.isEmpty ? $0.title : $0.album) }
    }

    private func go(to p: Double) {
        guard !items.isEmpty else { return }
        withAnimation(.spring(duration: 0.45, bounce: 0.12)) { pos = min(max(p.rounded(), 0), Double(items.count - 1)) }
    }

    /// Trackpads scroll smoothly and snap when you let go; mouse wheels move one record per notch.
    private func startScrollMonitor() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard event.window?.title == "Record Shelf", !items.isEmpty else { return event }
            let delta = event.scrollingDeltaY + event.scrollingDeltaX
            if event.hasPreciseScrollingDeltas {
                pos = min(max(pos - Double(delta) / 60, -0.4), Double(items.count - 1) + 0.4)
                settleWork?.cancel()
                let work = DispatchWorkItem { go(to: pos) }
                settleWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
            } else if delta != 0 {
                go(to: Double(index) + (delta < 0 ? 1 : -1))
            }
            return nil
        }
    }
}

/// Lays the sleeves out for a given front position. Used by the window and for screenshots.
struct CrateStage: View {
    let items: [(AlbumRecord, NSImage?)]
    let pos: Double
    let canvas: CGSize
    let playingID: String?
    var tap: (Int) -> Void = { _ in }

    var body: some View {
        let size = CrateLayout.sleeveSize(in: canvas)
        let lo = max(0, Int(floor(pos)) - 2), hi = min(items.count - 1, Int(ceil(pos)) + 9)
        ZStack(alignment: .topLeading) {
            Color.clear
            if lo <= hi {
                ForEach(lo...hi, id: \.self) { i in
                    let k = Double(i) - pos            // 0 = front, >0 = further back, <0 = flipped past
                    let t = CrateLayout.transform(k, size: size, canvas: canvas)
                    CrateSleeve(record: items[i].0, cover: items[i].1, size: size, isPlaying: items[i].0.id == playingID)
                        .rotation3DEffect(.degrees(t.angle), axis: (x: 1, y: 0, z: 0), anchor: .bottom, perspective: 0.35)
                        .scaleEffect(t.scale, anchor: .bottom)
                        .brightness(t.dim)
                        .opacity(t.opacity)
                        .position(x: canvas.width * 0.6 + t.x, y: t.bottom - CrateSleeve.height(size) / 2)
                        .zIndex(-k)
                        .onTapGesture { tap(i) }
                        .allowsHitTesting(t.opacity > 0.3)
                }
            }
        }
        .frame(width: canvas.width, height: canvas.height)
    }
}

enum CrateLayout {
    static func sleeveSize(in s: CGSize) -> CGFloat { max(150, min(s.height * 0.46, s.width * 0.33)) }

    struct T { var angle: Double; var scale: Double; var bottom: CGFloat; var x: CGFloat; var opacity: Double; var dim: Double }

    /// k = 0: the front sleeve, leaning back slightly. k > 0: sleeves behind, further up and smaller.
    /// k < 0: sleeves you've flipped past, falling forward and fading out.
    static func transform(_ k: Double, size: CGFloat, canvas: CGSize) -> T {
        let front = canvas.height * 0.80
        if k >= 0 {
            let near = min(k, 1)
            let rise = size * (0.30 * near + 0.115 * max(k - 1, 0))
            return T(angle: 14 + 16 * near + 2 * max(k - 1, 0),
                     scale: 1 - 0.07 * near - 0.035 * max(k - 1, 0),
                     bottom: front - rise,
                     x: size * 0.05 * k,
                     opacity: k > 7 ? max(0, 8 - k) : 1,
                     dim: -0.05 * near - 0.03 * max(k - 1, 0))
        } else {
            // Falls forward towards you and drops out of view.
            let f = min(-k, 1.5)
            return T(angle: 14 - 62 * min(f, 1), scale: 1 + 0.06 * f, bottom: front + size * 1.15 * f,
                     x: -size * 0.04 * f, opacity: max(0, 1 - 2.2 * max(f - 0.45, 0)), dim: 0.05 * f)
        }
    }
}

/// One album: the cover with a printed edge underneath, like a thick sleeve.
struct CrateSleeve: View {
    let record: AlbumRecord
    let cover: NSImage?
    let size: CGFloat
    let isPlaying: Bool

    static func height(_ size: CGFloat) -> CGFloat { size + size * 0.085 }

    var body: some View {
        let edge = size * 0.085
        let tone = CrateSleeve.edgeColor(cover)
        VStack(spacing: 0) {
            edgeStrip(edge: edge, tone: tone)
            ZStack {
                if let cover {
                    Image(nsImage: cover).resizable().interpolation(.high).aspectRatio(1, contentMode: .fill)
                } else {
                    LinearGradient(colors: [Color(white: 0.28), Color(white: 0.14)], startPoint: .top, endPoint: .bottom)
                        .overlay(Text(String(record.title.prefix(1)).uppercased())
                            .font(.system(size: size * 0.3, weight: .bold, design: .serif)).foregroundStyle(.white.opacity(0.35)))
                }
                // Soft sheen, like printed board.
                LinearGradient(colors: [.white.opacity(0.10), .clear, .black.opacity(0.10)], startPoint: .topLeading, endPoint: .bottomTrailing)
                if isPlaying {
                    Image(systemName: "waveform")
                        .font(.system(size: size * 0.09, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(size * 0.035)
                        .background(Circle().fill(.black.opacity(0.45)))
                        .symbolEffect(.variableColor.iterative)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(size * 0.04)
                }
            }
            .frame(width: size, height: size)
            .clipped()

        }
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .shadow(color: .black.opacity(0.45), radius: size * 0.05, y: size * 0.03)
    }

    /// The sleeve's top edge, with the title and artist printed on it (what you read when flipping through).
    private func edgeStrip(edge: CGFloat, tone: (fill: Color, ink: Color)) -> some View {
        HStack(spacing: edge * 0.35) {
            Text(record.title).font(.system(size: edge * 0.5, weight: .bold))
            Text(record.artist).font(.system(size: edge * 0.46, weight: .regular)).opacity(0.7)
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .foregroundStyle(tone.ink)
        .padding(.horizontal, edge * 0.45)
        .frame(width: size, height: edge)
        .background(LinearGradient(colors: [tone.fill, tone.fill.opacity(0.88)], startPoint: .top, endPoint: .bottom))
        .overlay(Rectangle().fill(.black.opacity(0.18)).frame(height: 1), alignment: .bottom)
    }

    private static var toneCache: [ObjectIdentifier: (fill: Color, ink: Color)] = [:]

    /// Edge colour taken from the cover, with dark or light print to match.
    static func edgeColor(_ cover: NSImage?) -> (fill: Color, ink: Color) {
        guard let cover else { return (Color(white: 0.85), Color(white: 0.15)) }
        if let c = toneCache[ObjectIdentifier(cover)] { return c }
        var result: (fill: Color, ink: Color) = (Color(white: 0.85), Color(white: 0.15))
        if let cg = cover.cgImageValue {
            let rgb = Tex.averageColor(cg)
            let light = RGB(r: 0.55 + rgb.r * 0.45, g: 0.55 + rgb.g * 0.45, b: 0.55 + rgb.b * 0.45)
            result = (Color(red: light.r, green: light.g, blue: light.b), Color(white: 0.12))
        }
        toneCache[ObjectIdentifier(cover)] = result
        return result
    }
}

/// Soft light in the cover's colours behind the crate.
struct CrateBackdrop: View {
    let cover: NSImage?

    private static var cache: [ObjectIdentifier: (Color, Color)] = [:]

    private var colours: (Color, Color) {
        guard let cover else { return (Color(white: 0.16), Color(white: 0.08)) }
        if let c = Self.cache[ObjectIdentifier(cover)] { return c }
        var a = Color(white: 0.18), b = Color(white: 0.08)
        if let cg = cover.cgImageValue {
            let avg = Tex.averageColor(cg)
            b = Color(red: avg.r * 0.35, green: avg.g * 0.35, blue: avg.b * 0.35)
            if let acc = AlbumMood.accent(of: cover)?.usingColorSpace(.sRGB) {
                a = Color(red: acc.redComponent * 0.55, green: acc.greenComponent * 0.55, blue: acc.blueComponent * 0.55)
            } else {
                a = Color(red: avg.r * 0.6, green: avg.g * 0.6, blue: avg.b * 0.6)
            }
        }
        Self.cache[ObjectIdentifier(cover)] = (a, b)
        return (a, b)
    }

    var body: some View {
        let (a, b) = colours
        ZStack {
            Color(white: 0.05)
            RadialGradient(colors: [a, b, Color(white: 0.04)], center: UnitPoint(x: 0.62, y: 0.35),
                           startRadius: 20, endRadius: 900)
        }
        .animation(.easeInOut(duration: 0.6), value: cover.map { ObjectIdentifier($0) })
    }
}

/// Details of the sleeve in front.
struct CrateInfo: View {
    let record: AlbumRecord
    let isCurrent: Bool
    let playing: Bool
    var position: String = ""
    let play: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text((isCurrent ? (playing ? "NOW PLAYING" : "PAUSED") : "IN YOUR CRATE") + (position.isEmpty ? "" : "  ·  \(position)"))
                .font(.system(size: 10, weight: .semibold)).tracking(2.5).foregroundStyle(.white.opacity(0.55))
            Text(record.title)
                .font(.system(size: 26, weight: .semibold, design: .serif)).foregroundStyle(.white)
                .lineLimit(2).padding(.top, 6)
            Text(record.artist)
                .font(.system(size: 15)).foregroundStyle(.white.opacity(0.78)).lineLimit(1).padding(.top, 3)
            Text("\(record.playCount) play\(record.playCount == 1 ? "" : "s") · last \(record.lastPlayed.formatted(.relative(presentation: .named)))")
                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.45)).padding(.top, 4)
            Label(isCurrent && playing ? "Playing" : "Play", systemImage: isCurrent && playing ? "waveform" : "play.fill")
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 18).padding(.vertical, 8)
                .background(Capsule().fill(.white.opacity(0.92)))
                .foregroundStyle(.black)
                .contentShape(Capsule())
                .onTapGesture(perform: play)
                .padding(.top, 16)
            Text("Scroll or use the arrow keys to flip through. Click a record to pull it out.")
                .font(.system(size: 10)).foregroundStyle(.white.opacity(0.35))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Static version of the crate for screenshots (`--crate-snapshot`).
struct CratePreview: View {
    let items: [(AlbumRecord, NSImage)]
    let focus: Double
    let canvas: CGSize

    var body: some View {
        let i = Int(focus.rounded())
        ZStack {
            CrateBackdrop(cover: items[i].1)
            CrateStage(items: items.map { ($0.0, Optional($0.1)) }, pos: focus, canvas: canvas, playingID: items[i].0.id)
            CrateInfo(record: items[i].0, isCurrent: true, playing: true, position: "\(i + 1) of \(items.count)") {}
                .frame(width: max(220, canvas.width * 0.3))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(28)
        }
        .frame(width: canvas.width, height: canvas.height)
        .clipped()
        .environment(\.colorScheme, .dark)
    }
}
