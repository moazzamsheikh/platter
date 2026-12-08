import AppKit
import CryptoKit

/// One album on your shelf. Albums are added automatically as you listen.
struct AlbumRecord: Codable, Identifiable, Hashable {
    var id: String            // normalized "artist|album"
    var title: String         // album name
    var artist: String
    var source: String        // PlayerSource raw value
    var trackURI: String      // a track from this album you played (used to play it again)
    var lastTrack: String
    var firstPlayed: Date
    var lastPlayed: Date
    var playCount: Int
    var hasCover: Bool

    static func key(artist: String, album: String) -> String {
        "\(artist)|\(album)".lowercased().trimmingCharacters(in: .whitespaces)
    }
}

/// One song you listened to (for the "Recently Played" list).
struct TrackPlay: Codable, Identifiable, Hashable {
    var id: String { "\(trackURI)@\(date.timeIntervalSince1970)" }
    var title: String
    var artist: String
    var album: String
    var albumID: String
    var source: String
    var trackURI: String
    var date: Date
}

@MainActor
final class AlbumLibrary: ObservableObject {
    static let shared = AlbumLibrary()

    @Published private(set) var records: [AlbumRecord] = []
    @Published private(set) var history: [TrackPlay] = []      // newest first

    private let folder: URL
    private let coversFolder: URL
    private var coverCache: [String: NSImage] = [:]
    private var lastCountedTrack: String?
    private var saveWork: DispatchWorkItem?

    init(folder: URL? = nil) {
        let base = folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Platter", isDirectory: true)
        self.folder = base
        coversFolder = base.appendingPathComponent("Covers", isDirectory: true)
        try? FileManager.default.createDirectory(at: coversFolder, withIntermediateDirectories: true)
        load()
    }

    /// Most recently played first.
    var byRecent: [AlbumRecord] { records.sorted { $0.lastPlayed > $1.lastPlayed } }

    // MARK: Recording plays

    /// Puts the album on the shelf as soon as it shows up (even paused); counts a play once it plays.
    func recordPlay(_ s: TrackSnapshot) {
        guard !s.album.isEmpty || !s.title.isEmpty else { return }
        let album = s.album.isEmpty ? s.title : s.album
        let key = AlbumRecord.key(artist: s.artist, album: album)
        let now = Date()
        let trackKey = "\(s.source.rawValue):\(s.id)"
        let countIt = s.state == .playing && trackKey != lastCountedTrack
        let isNew = !records.contains { $0.id == key }
        guard countIt || isNew else { return }
        if countIt { lastCountedTrack = trackKey }

        if let i = records.firstIndex(where: { $0.id == key }) {
            records[i].lastPlayed = now
            records[i].playCount += 1
            records[i].trackURI = s.id
            records[i].lastTrack = s.title
            records[i].source = s.source.rawValue
        } else {
            records.append(AlbumRecord(id: key, title: album, artist: s.artist, source: s.source.rawValue,
                                       trackURI: s.id, lastTrack: s.title, firstPlayed: now, lastPlayed: now,
                                       playCount: countIt ? 1 : 0, hasCover: false))
        }
        if countIt || history.first?.trackURI != s.id {
            history.removeAll { $0.trackURI == s.id && now.timeIntervalSince($0.date) < 600 }
            history.insert(TrackPlay(title: s.title, artist: s.artist, album: album, albumID: key,
                                     source: s.source.rawValue, trackURI: s.id, date: now), at: 0)
            if history.count > 300 { history.removeLast(history.count - 300) }
        }
        scheduleSave()
    }

    func setCover(_ image: NSImage, for s: TrackSnapshot) {
        let key = AlbumRecord.key(artist: s.artist, album: s.album.isEmpty ? s.title : s.album)
        guard let i = records.firstIndex(where: { $0.id == key }), !records[i].hasCover else { return }
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.88]) else { return }
        try? jpg.write(to: coverURL(key))
        coverCache[key] = image
        records[i].hasCover = true
        scheduleSave()
    }

    func remove(_ record: AlbumRecord) {
        records.removeAll { $0.id == record.id }
        try? FileManager.default.removeItem(at: coverURL(record.id))
        coverCache[record.id] = nil
        scheduleSave()
    }

    // MARK: Covers

    func cover(for id: String) -> NSImage? {
        if let c = coverCache[id] { return c }
        guard let img = NSImage(contentsOf: coverURL(id)) else { return nil }
        coverCache[id] = img
        return img
    }

    private func coverURL(_ id: String) -> URL {
        let hash = SHA256.hash(data: Data(id.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return coversFolder.appendingPathComponent("\(hash).jpg")
    }

    // MARK: Persistence

    private var fileURL: URL { folder.appendingPathComponent("library.json") }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let saved = try? decoder.decode(SavedLibrary.self, from: data) {
            records = saved.records
            history = saved.history
        } else {
            records = (try? decoder.decode([AlbumRecord].self, from: data)) ?? []
        }
    }

    private struct SavedLibrary: Codable {
        var records: [AlbumRecord]
        var history: [TrackPlay]
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let snapshot = SavedLibrary(records: records, history: history)
        let url = fileURL
        let work = DispatchWorkItem {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = .prettyPrinted
            if let data = try? encoder.encode(snapshot) { try? data.write(to: url, options: .atomic) }
        }
        saveWork = work
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1, execute: work)
    }

    /// Used by the preview renderer.
    func injectForPreview(_ list: [AlbumRecord], covers: [String: NSImage]) {
        records = list
        coverCache.merge(covers) { $1 }
    }
}
