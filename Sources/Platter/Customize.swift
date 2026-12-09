import AppKit
import SwiftUI

/// Something you can pick in the Customize window.
enum CustomizeTile: Hashable {
    case room(RoomStyle), turntable(TurntableStyle), flowers(Flowers), outfit(CompanionOutfit)
}

/// Picture previews for the tiles (photos of the actual room, made by the room's renderer).
@MainActor
final class TileImages: ObservableObject {
    @Published private(set) var images: [CustomizeTile: NSImage] = [:]
    var source: (CustomizeTile) -> NSImage? = { _ in nil }
    private var queue: [CustomizeTile] = []

    func image(_ t: CustomizeTile) -> NSImage? { images[t] }

    /// Makes the missing previews one per run-loop turn, so the window stays responsive.
    func load(_ tiles: [CustomizeTile], refresh: Bool = false) {
        if refresh { images = [:] }
        queue = tiles.filter { images[$0] == nil }
        next()
    }

    private func next() {
        guard !queue.isEmpty else { return }
        let t = queue.removeFirst()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let img = self.source(t) { self.images[t] = img }
            self.next()
        }
    }
}

@MainActor
final class CustomizeWindow {
    static let shared = CustomizeWindow()
    let images = TileImages()
    private var window: NSWindow?

    func show(settings: Settings) {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 720),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Customize Room"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.appearance = NSAppearance(named: .darkAqua)
            w.isReleasedWhenClosed = false
            w.minSize = NSSize(width: 720, height: 560)
            w.contentView = NSHostingView(rootView: CustomizeView(settings: settings, images: images))
            w.center()
            w.setFrameAutosaveName("CustomizeRoom")
            window = w
        }
        images.load(CustomizeView.allTiles, refresh: true)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct CustomizeView: View {
    @ObservedObject var settings: Settings
    @ObservedObject var images: TileImages

    static var allTiles: [CustomizeTile] {
        RoomStyle.allCases.map { .room($0) } + TurntableStyle.allCases.map { .turntable($0) }
            + Flowers.allCases.map { .flowers($0) } + CompanionOutfit.allCases.map { .outfit($0) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Customize Room").font(.system(size: 26, weight: .semibold, design: .serif))
                    Text("Everything here is a real photo of the room. Pick what you like; it changes right away.")
                        .foregroundStyle(.secondary)
                }
                section("Room") {
                    ForEach(RoomStyle.allCases, id: \.self) { r in
                        let installed = PlateAssets.hasRoom(r.rawValue)
                        Tile(image: images.image(.room(r)), title: r.title,
                             subtitle: installed ? subtitle(r) : "Not installed",
                             selected: settings.room == r, aspect: 1.6, width: 240) {
                            if installed { settings.room = r }
                        }
                        .opacity(installed ? 1 : 0.45)
                    }
                }
                section("Turntable") {
                    ForEach(TurntableStyle.allCases, id: \.self) { t in
                        Tile(image: images.image(.turntable(t)), title: t.title, subtitle: subtitle(t),
                             selected: settings.turntable == t, aspect: 1.35, width: 200) { settings.turntable = t }
                    }
                }
                section("Flowers") {
                    ForEach(Flowers.allCases, id: \.self) { f in
                        Tile(image: images.image(.flowers(f)), title: f.title, subtitle: nil,
                             selected: settings.flowers == f, aspect: 0.8, width: 128) { settings.flowers = f }
                    }
                }
                section("Bear") {
                    ForEach(CompanionOutfit.allCases, id: \.self) { o in
                        Tile(image: images.image(.outfit(o)), title: o.title, subtitle: nil,
                             selected: settings.outfit == o, aspect: 0.8, width: 128) { settings.outfit = o }
                    }
                }
                section("Light") {
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("Time of day", selection: $settings.lighting) {
                            ForEach(RoomLighting.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .frame(width: 360)
                        Picker("Match light to album", selection: $settings.roomMood) {
                            ForEach(RoomMood.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 360)
                        Toggle("Lamp on", isOn: $settings.lampOn)
                        if settings.room.butterflies {
                            Toggle("Butterflies", isOn: $settings.butterflies)
                        }
                    }
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, 40)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: NSColor(calibratedWhite: 0.09, alpha: 1)))
        .onChange(of: settings.room) { _, _ in
            images.load(CustomizeView.allTiles, refresh: true)      // new room, new photos
        }
        .onChange(of: settings.lighting) { _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { images.load(CustomizeView.allTiles, refresh: true) }
        }
    }

    private func subtitle(_ r: RoomStyle) -> String {
        switch r {
        case .studio: "Warm plaster, walnut, a modern deck"
        case .den: "Green damask, mahogany, an oil painting"
        case .garden: "A steel window onto the garden, butterflies"
        }
    }

    private func subtitle(_ t: TurntableStyle) -> String {
        switch t {
        case .modern: "Walnut plinth, aluminium platter"
        case .suitcase: "Opens when the music starts"
        case .vintage: "Teak, hammertone, S-shaped arm"
        }
    }

    @ViewBuilder
    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.4)
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) { content() }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 2)
            }
        }
    }
}

private struct Tile: View {
    let image: NSImage?
    let title: String
    let subtitle: String?
    let selected: Bool
    let aspect: CGFloat
    let width: CGFloat
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.05))
                    if let image {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                            .transition(.opacity)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(width: width, height: width / aspect)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(selected ? Color.accentColor : Color.white.opacity(hover ? 0.35 : 0.1),
                                      lineWidth: selected ? 3 : 1)
                )
                .shadow(color: .black.opacity(0.4), radius: hover ? 10 : 5, y: 3)
                .scaleEffect(hover ? 1.02 : 1)
                HStack(spacing: 5) {
                    if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
                    Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                }
                if let subtitle {
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                        .frame(width: width, alignment: .leading)
                }
            }
            .frame(width: width, alignment: .leading)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hover = h } }
        .animation(.easeOut(duration: 0.2), value: image != nil)
    }
}
