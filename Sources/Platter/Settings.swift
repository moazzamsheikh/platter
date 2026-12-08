import Foundation
import Combine

enum WindowMode: String, CaseIterable {
    case desktop, floating, normal

    var title: String {
        switch self {
        case .desktop: "On Desktop (behind windows)"
        case .floating: "Floating (above windows)"
        case .normal: "Normal Window"
        }
    }
}

enum DeckSize: String, CaseIterable {
    case small, medium, large, huge

    var width: CGFloat {
        switch self {
        case .small: 260
        case .medium: 340
        case .large: 440
        case .huge: 580
        }
    }

    var title: String { rawValue.capitalized }
}

enum DeckStyle: String, CaseIterable {
    case walnut, black, white

    var title: String {
        switch self {
        case .walnut: "Walnut"
        case .black: "Matte Black"
        case .white: "Arctic White"
        }
    }
}

enum SourcePreference: String, CaseIterable {
    case auto, spotify, music

    var title: String {
        switch self {
        case .auto: "Automatic"
        case .spotify: "Spotify only"
        case .music: "Apple Music only"
        }
    }
}

enum SceneMode: String, CaseIterable {
    case room, widget

    var title: String {
        switch self {
        case .room: "Listening Room (wallpaper)"
        case .widget: "Turntable Widget"
        }
    }
}

/// User preferences, persisted in UserDefaults.
@MainActor
final class Settings: ObservableObject {
    static let shared = Settings()

    private let store: UserDefaults

    @Published var windowMode: WindowMode { didSet { store.set(windowMode.rawValue, forKey: "windowMode") } }
    @Published var size: DeckSize { didSet { store.set(size.rawValue, forKey: "size") } }
    @Published var style: DeckStyle { didSet { store.set(style.rawValue, forKey: "style") } }
    @Published var source: SourcePreference { didSet { store.set(source.rawValue, forKey: "source") } }
    @Published var showInfo: Bool { didSet { store.set(showInfo, forKey: "showInfo") } }
    @Published var lockPosition: Bool { didSet { store.set(lockPosition, forKey: "lockPosition") } }
    @Published var hidden: Bool { didSet { store.set(hidden, forKey: "hidden") } }
    @Published var scene: SceneMode { didSet { store.set(scene.rawValue, forKey: "scene") } }
    @Published var lighting: RoomLighting { didSet { store.set(lighting.rawValue, forKey: "lighting") } }
    @Published var roomInteractive: Bool { didSet { store.set(roomInteractive, forKey: "roomInteractive") } }
    @Published var roomSmooth: Bool { didSet { store.set(roomSmooth, forKey: "roomSmooth") } }
    @Published var roomCaption: Bool { didSet { store.set(roomCaption, forKey: "roomCaption") } }
    @Published var roomMood: RoomMood { didSet { store.set(roomMood.rawValue, forKey: "roomMood") } }

    init(store: UserDefaults = .standard) {
        self.store = store
        windowMode = WindowMode(rawValue: store.string(forKey: "windowMode") ?? "") ?? .desktop
        size = DeckSize(rawValue: store.string(forKey: "size") ?? "") ?? .medium
        style = DeckStyle(rawValue: store.string(forKey: "style") ?? "") ?? .walnut
        source = SourcePreference(rawValue: store.string(forKey: "source") ?? "") ?? .auto
        showInfo = store.object(forKey: "showInfo") as? Bool ?? true
        lockPosition = store.bool(forKey: "lockPosition")
        hidden = store.bool(forKey: "hidden")
        scene = SceneMode(rawValue: store.string(forKey: "scene") ?? "") ?? .room
        lighting = RoomLighting(rawValue: store.string(forKey: "lighting") ?? "") ?? .auto
        roomInteractive = store.object(forKey: "roomInteractive") as? Bool ?? true
        roomSmooth = store.bool(forKey: "roomSmooth")
        roomCaption = store.object(forKey: "roomCaption") as? Bool ?? true
        roomMood = RoomMood(rawValue: store.string(forKey: "roomMood") ?? "") ?? .vivid
    }

    var savedTopLeft: CGPoint? {
        get {
            guard store.object(forKey: "originX") != nil else { return nil }
            return CGPoint(x: store.double(forKey: "originX"), y: store.double(forKey: "originY"))
        }
        set {
            guard let p = newValue else { return }
            store.set(p.x, forKey: "originX")
            store.set(p.y, forKey: "originY")
        }
    }
}
