import AppKit
import SwiftUI

enum ShelfSort: String, CaseIterable, Identifiable {
    case recent = "Recently Played", plays = "Most Played", title = "Album A–Z", artist = "Artist A–Z"
    var id: String { rawValue }
}

struct ShelfBrowserView: View {
    @ObservedObject var library: AlbumLibrary
    @ObservedObject var model: NowPlayingModel
    @State private var search = ""
    @State private var sort: ShelfSort = .recent
    @State private var tab = 2

    private var items: [AlbumRecord] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let filtered = q.isEmpty ? library.records : library.records.filter {
            $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q)
        }
        switch sort {
        case .recent: return filtered.sorted { $0.lastPlayed > $1.lastPlayed }
        case .plays: return filtered.sorted { ($0.playCount, $0.lastPlayed) > ($1.playCount, $1.lastPlayed) }
        case .title: return filtered.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .artist: return filtered.sorted {
            ($0.artist.lowercased(), $0.title.lowercased()) < ($1.artist.lowercased(), $1.title.lowercased())
        }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Record Shelf").font(.system(size: 22, weight: .semibold, design: .serif))
                    Text("\(library.records.count) albums · grows as you listen")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("", selection: $tab) {
                    Text("Crate").tag(2)
                    Text("Albums").tag(0)
                    Text("Recent Songs").tag(1)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 280)
                Picker("", selection: $sort) {
                    ForEach(ShelfSort.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .frame(width: 170)
                .opacity(tab == 1 ? 0 : 1)
                .disabled(tab == 1)
                TextField("Search albums or artists", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
            }
            .padding(.horizontal, 24)
            .padding(.top, 34)
            .padding(.bottom, 16)

            Divider().opacity(0.3)

            if tab == 1 {
                RecentSongsList(library: library, model: model, search: search)
            } else if tab == 2 && !items.isEmpty {
                CrateView(library: library, model: model, items: items)
                    .id(sort.rawValue + search)
            } else if library.records.isEmpty || items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "opticaldisc").font(.system(size: 44)).foregroundStyle(.secondary)
                    Text(library.records.isEmpty ? "Your shelf is empty" : "No albums match").font(.headline)
                    Text(library.records.isEmpty ? "Play albums in Spotify or Apple Music and they'll appear here." : "Try a different search.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 22)], spacing: 26) {
                        ForEach(items) { record in
                            AlbumTile(record: record, cover: library.cover(for: record.id),
                                      isPlaying: isCurrent(record))
                                .onTapGesture { model.play(record) }
                                .contextMenu {
                                    Button("Play") { model.play(record) }
                                    Button("Remove from Shelf", role: .destructive) { library.remove(record) }
                                }
                        }
                    }
                    .padding(24)
                }
            }
        }
        .frame(minWidth: 640, minHeight: 460)
        .background(Color(nsColor: NSColor(white: 0.09, alpha: 1)))
    }

    private func isCurrent(_ r: AlbumRecord) -> Bool {
        guard let s = model.snapshot else { return false }
        return AlbumRecord.key(artist: s.artist, album: s.album) == r.id
    }
}

struct AlbumTile: View {
    let record: AlbumRecord
    let cover: NSImage?
    let isPlaying: Bool
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                if let cover {
                    Image(nsImage: cover).resizable().aspectRatio(1, contentMode: .fill)
                } else {
                    LinearGradient(colors: [Color(white: 0.25), Color(white: 0.12)], startPoint: .top, endPoint: .bottom)
                        .overlay(Text(String(record.title.prefix(1)).uppercased())
                            .font(.system(size: 48, weight: .bold, design: .serif)).foregroundStyle(.white.opacity(0.4)))
                }
                if hovering || isPlaying {
                    Color.black.opacity(0.35)
                    Image(systemName: isPlaying ? "waveform" : "play.circle.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(.white.opacity(0.95))
                        .symbolEffect(.variableColor.iterative, isActive: isPlaying)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .shadow(color: .black.opacity(0.5), radius: hovering ? 12 : 6, y: hovering ? 8 : 3)
            .scaleEffect(hovering ? 1.03 : 1)

            Text(record.title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(2)
            Text(record.artist)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text("\(record.playCount) play\(record.playCount == 1 ? "" : "s") · \(record.lastPlayed.formatted(.relative(presentation: .named)))")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
        .help("\(record.title) — \(record.artist)\nLast track: \(record.lastTrack)")
    }
}

@MainActor
final class ShelfBrowserController {
    private var window: NSWindow?
    private let library: AlbumLibrary
    private let model: NowPlayingModel

    init(library: AlbumLibrary, model: NowPlayingModel) {
        self.library = library
        self.model = model
    }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 680),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Record Shelf"
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.appearance = NSAppearance(named: .darkAqua)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: ShelfBrowserView(library: library, model: model))
            w.center()
            w.setFrameAutosaveName("RecordShelf")
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct RecentSongsList: View {
    @ObservedObject var library: AlbumLibrary
    @ObservedObject var model: NowPlayingModel
    let search: String

    var body: some View {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let songs = q.isEmpty ? library.history : library.history.filter {
            $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q) || $0.album.lowercased().contains(q)
        }
        if songs.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "music.note.list").font(.system(size: 40)).foregroundStyle(.secondary)
                Text("No songs yet").font(.headline)
                Text("Songs you play show up here, newest first.").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(songs) { song in
                        SongRow(song: song, cover: library.cover(for: song.albumID),
                                isPlaying: model.snapshot?.id == song.trackURI && model.isPlaying)
                            .onTapGesture { model.play(uri: song.trackURI, source: song.source) }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
    }
}

struct SongRow: View {
    let song: TrackPlay
    let cover: NSImage?
    let isPlaying: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                if let cover {
                    Image(nsImage: cover).resizable().aspectRatio(1, contentMode: .fill)
                } else {
                    Color(white: 0.2)
                }
                if hovering || isPlaying {
                    Color.black.opacity(0.4)
                    Image(systemName: isPlaying ? "waveform" : "play.fill").foregroundStyle(.white)
                }
            }
            .frame(width: 46, height: 46)
            .clipShape(RoundedRectangle(cornerRadius: 4))

            VStack(alignment: .leading, spacing: 3) {
                Text(song.title).font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isPlaying ? Color.accentColor : .primary)
                Text("\(song.artist) — \(song.album)").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer()
            Text(song.date.formatted(.relative(presentation: .named)))
                .font(.system(size: 11)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(hovering ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}
