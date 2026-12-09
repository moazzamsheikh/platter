import AppKit
import SwiftUI
import Combine
import ServiceManagement

/// Borderless, transparent panel that never steals focus from your other apps.
final class DeckPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Lets the first click on the deck act immediately, even when another app is active.
final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let settings = Settings.shared
    lazy var model = NowPlayingModel(settings: settings)
    let library = AlbumLibrary.shared
    private var roomController: RoomController!
    private lazy var shelfBrowser = ShelfBrowserController(library: library, model: model)

    private var panel: DeckPanel!
    private var statusItem: NSStatusItem!
    private var cancellables = Set<AnyCancellable>()
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildPanel()
        roomController = RoomController(model: model, library: library, settings: settings)
        roomController.onOpenShelf = { [weak self] in self?.shelfBrowser.show() }
        CustomizeWindow.shared.images.source = { [weak self] in self?.roomController.thumbnail(for: $0) }
        buildStatusItem()
        model.start()

        // Every album you play goes on the shelf.
        model.$snapshot
            .compactMap { $0 }
            .sink { [weak self] in self?.library.recordPlay($0) }
            .store(in: &cancellables)
        model.$coverImage
            .compactMap { $0 }
            .sink { [weak self] image in
                guard let self, let s = self.model.snapshot else { return }
                self.library.setCover(image, for: s)
            }
            .store(in: &cancellables)
        settings.$scene
            .sink { [weak self] in self?.apply(scene: $0) }
            .store(in: &cancellables)

        settings.$windowMode
            .sink { [weak self] in self?.apply(mode: $0) }
            .store(in: &cancellables)
        Publishers.CombineLatest(settings.$size, settings.$showInfo)
            .sink { [weak self] size, info in self?.resize(width: size.width, showInfo: info) }
            .store(in: &cancellables)
        settings.$source
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.model.refresh() }
            .store(in: &cancellables)
    }

    // MARK: Window

    private func buildPanel() {
        panel = DeckPanel()
        let root = DeckView(model: model, settings: settings,
                            onDragChanged: { [weak self] in self?.dragChanged() },
                            onDragEnded: { [weak self] in self?.dragEnded() })
        panel.contentView = ClickThroughHostingView(rootView: root)

        let size = Deck.windowSize(width: settings.size.width, showInfo: settings.showInfo)
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let topLeft = settings.savedTopLeft.flatMap { p in
            // Ignore a saved spot that is no longer on any screen (e.g. external display unplugged).
            NSScreen.screens.contains { $0.frame.insetBy(dx: -20, dy: -20).contains(p) } ? p : nil
        } ?? CGPoint(x: screen.maxX - size.width - 40, y: screen.maxY - 40)
        panel.setFrame(NSRect(x: topLeft.x, y: topLeft.y - size.height, width: size.width, height: size.height),
                       display: true)

        NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                               object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Stop animating when the deck is covered, to save energy.
                self.model.windowVisible = self.panel.occlusionState.contains(.visible)
            }
        }
    }

    private func apply(scene: SceneMode) {
        if settings.hidden {
            panel.orderOut(nil)
            roomController.hide()
            return
        }
        switch scene {
        case .room:
            panel.orderOut(nil)
            roomController.show()
        case .widget:
            roomController.hide()
            panel.orderFrontRegardless()
        }
    }

    private func apply(mode: WindowMode) {
        switch mode {
        case .desktop:
            // Just above the desktop icons, below every normal window.
            panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        case .floating:
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        case .normal:
            panel.level = .normal
            panel.collectionBehavior = [.managed]
        }
        if !settings.hidden && settings.scene == .widget { panel.orderFrontRegardless() }
    }

    private func resize(width: CGFloat, showInfo: Bool) {
        guard let panel else { return }
        let size = Deck.windowSize(width: width, showInfo: showInfo)
        let top = panel.frame.maxY
        panel.setFrame(NSRect(x: panel.frame.minX, y: top - size.height, width: size.width, height: size.height),
                       display: true, animate: false)
    }

    private func dragChanged() {
        guard !settings.lockPosition else { return }
        let mouse = NSEvent.mouseLocation
        if dragStart == nil { dragStart = (mouse, panel.frame.origin) }
        guard let start = dragStart else { return }
        panel.setFrameOrigin(NSPoint(x: start.origin.x + mouse.x - start.mouse.x,
                                     y: start.origin.y + mouse.y - start.mouse.y))
    }

    private func dragEnded() {
        dragStart = nil
        settings.savedTopLeft = CGPoint(x: panel.frame.minX, y: panel.frame.maxY)
    }

    // MARK: Menu bar

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: "Platter")
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        if let s = model.snapshot {
            let header = NSMenuItem(title: "\(s.title) — \(s.artist)", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            menu.addItem(item(model.isPlaying ? "Pause" : "Play", #selector(playPause)))
            menu.addItem(item("Next Track", #selector(nextTrack)))
            menu.addItem(item("Previous Track", #selector(previousTrack)))
        } else {
            let header = NSMenuItem(title: "Nothing playing", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            menu.addItem(item("Open Spotify", #selector(openPlayer)))
        }
        menu.addItem(.separator())

        let shelf = item("Open Record Shelf…", #selector(openShelf))
        shelf.keyEquivalent = "r"
        menu.addItem(shelf)
        menu.addItem(.separator())

        menu.addItem(submenu("Scene", SceneMode.allCases, current: settings.scene, #selector(setScene(_:))) { $0.title })
        menu.addItem(item(settings.hidden ? "Show Platter" : "Hide Platter", #selector(toggleHidden)))
        if settings.scene == .room {
            let rooms = submenu("Room", RoomStyle.allCases, current: settings.room, #selector(setRoom(_:))) { $0.title }
            rooms.submenu?.autoenablesItems = false
            for it in rooms.submenu?.items ?? [] {
                it.isEnabled = PlateAssets.hasRoom(it.representedObject as? String ?? "")
            }
            menu.addItem(rooms)
            menu.addItem(item("Customize Room…", #selector(openCustomize)))
            menu.addItem(.separator())
            menu.addItem(submenu("Lighting", RoomLighting.allCases, current: settings.lighting, #selector(setLighting(_:))) { $0.title })
            menu.addItem(toggle("Lamp On", settings.lampOn, #selector(toggleLamp)))
            menu.addItem(submenu("Match Light to Album", RoomMood.allCases, current: settings.roomMood, #selector(setMood(_:))) { $0.title })
            menu.addItem(submenu("Turntable", TurntableStyle.allCases, current: settings.turntable, #selector(setTurntable(_:))) { $0.title })
            menu.addItem(submenu("Flowers", Flowers.allCases, current: settings.flowers, #selector(setFlowers(_:))) { $0.title })
            menu.addItem(submenu("Bear", CompanionOutfit.allCases, current: settings.outfit, #selector(setOutfit(_:))) { $0.title })
            if settings.room.butterflies {
                menu.addItem(toggle("Butterflies", settings.butterflies, #selector(toggleButterflies)))
            }
            menu.addItem(toggle("Show Now Playing Caption", settings.roomCaption, #selector(toggleCaption)))
            menu.addItem(toggle("Clickable Room (covers desktop icons)", settings.roomInteractive, #selector(toggleInteractive)))
            menu.addItem(toggle("Smooth Animation (60 fps)", settings.roomSmooth, #selector(toggleSmooth)))
        } else {
            menu.addItem(submenu("Turntable Style", DeckStyle.allCases, current: settings.style, #selector(setStyle(_:))) { $0.title })
            menu.addItem(submenu("Position", WindowMode.allCases, current: settings.windowMode, #selector(setMode(_:))) { $0.title })
            menu.addItem(submenu("Size", DeckSize.allCases, current: settings.size, #selector(setSize(_:))) { $0.title })
            menu.addItem(toggle("Show Track Info", settings.showInfo, #selector(toggleInfo)))
            menu.addItem(toggle("Lock Position", settings.lockPosition, #selector(toggleLock)))
        }
        menu.addItem(submenu("Music Source", SourcePreference.allCases, current: settings.source, #selector(setSource(_:))) { $0.title })
        menu.addItem(toggle("Launch at Login", SMAppService.mainApp.status == .enabled, #selector(toggleLogin)))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Platter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
        i.target = self
        return i
    }

    private func toggle(_ title: String, _ on: Bool, _ action: Selector) -> NSMenuItem {
        let i = item(title, action)
        i.state = on ? .on : .off
        return i
    }

    private func submenu<T: RawRepresentable & Equatable>(_ title: String, _ options: [T], current: T,
                                                          _ action: Selector, label: (T) -> String) -> NSMenuItem
    where T.RawValue == String {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for option in options {
            let i = item(label(option), action)
            i.representedObject = option.rawValue
            i.state = option == current ? .on : .off
            sub.addItem(i)
        }
        parent.submenu = sub
        return parent
    }

    @objc private func playPause() { model.playPause() }
    @objc private func nextTrack() { model.next() }
    @objc private func previousTrack() { model.previous() }
    @objc private func openPlayer() { model.openPlayer() }

    @objc private func toggleHidden() {
        settings.hidden.toggle()
        apply(scene: settings.scene)
    }

    @objc private func openShelf() { shelfBrowser.show() }
    @objc private func toggleCaption() { settings.roomCaption.toggle() }
    @objc private func toggleInteractive() { settings.roomInteractive.toggle() }
    @objc private func toggleSmooth() { settings.roomSmooth.toggle() }
    @objc private func setScene(_ sender: NSMenuItem) {
        if let v = SceneMode(rawValue: sender.representedObject as? String ?? "") { settings.scene = v }
    }
    @objc private func setLighting(_ sender: NSMenuItem) {
        if let v = RoomLighting(rawValue: sender.representedObject as? String ?? "") { settings.lighting = v }
    }

    @objc private func toggleLamp() { settings.lampOn.toggle() }

    @objc private func setRoom(_ sender: NSMenuItem) {
        if let v = RoomStyle(rawValue: sender.representedObject as? String ?? "") { settings.room = v }
    }

    @objc private func toggleButterflies() { settings.butterflies.toggle() }

    @objc private func openCustomize() {
        CustomizeWindow.shared.show(settings: settings)
    }

    @objc private func setTurntable(_ sender: NSMenuItem) {
        if let v = TurntableStyle(rawValue: sender.representedObject as? String ?? "") { settings.turntable = v }
    }

    @objc private func setFlowers(_ sender: NSMenuItem) {
        if let v = Flowers(rawValue: sender.representedObject as? String ?? "") { settings.flowers = v }
    }

    @objc private func setOutfit(_ sender: NSMenuItem) {
        if let v = CompanionOutfit(rawValue: sender.representedObject as? String ?? "") { settings.outfit = v }
    }

    @objc private func setMood(_ sender: NSMenuItem) {
        if let v = RoomMood(rawValue: sender.representedObject as? String ?? "") { settings.roomMood = v }
    }

    @objc private func toggleInfo() { settings.showInfo.toggle() }
    @objc private func toggleLock() { settings.lockPosition.toggle() }

    @objc private func setMode(_ sender: NSMenuItem) {
        if let v = WindowMode(rawValue: sender.representedObject as? String ?? "") { settings.windowMode = v }
    }
    @objc private func setSize(_ sender: NSMenuItem) {
        if let v = DeckSize(rawValue: sender.representedObject as? String ?? "") { settings.size = v }
    }
    @objc private func setStyle(_ sender: NSMenuItem) {
        if let v = DeckStyle(rawValue: sender.representedObject as? String ?? "") { settings.style = v }
    }
    @objc private func setSource(_ sender: NSMenuItem) {
        if let v = SourcePreference(rawValue: sender.representedObject as? String ?? "") { settings.source = v }
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't change Launch at Login"
            alert.informativeText = "Move Platter into your Applications folder and try again.\n\n\(error.localizedDescription)"
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }
}
