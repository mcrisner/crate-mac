import Foundation

/// Maintains ~/Music/rekordbox-import.xml. rekordbox reads it as its
/// "Imported Library"; each album/playlist link becomes a playlist under an
/// "Inbox" folder. Crate never touches rekordbox's own database.
public actor RekordboxXML {
    public struct Playlist: Codable, Sendable {
        public var id: UUID
        public var name: String
        public var paths: [String]
        public var created: Date
    }

    private var playlists: [Playlist] = []
    private let stateURL: URL
    public let xmlURL: URL
    /// The saved state exists but can't be read: never overwrite it.
    private var unreadable = false
    private var writing = false
    private var writeAgain = false
    private let readTags: @Sendable ([String]) async throws -> [String: TagRecord]

    public static let defaultStateURL = Paths.appSupport.appendingPathComponent("rekordbox-playlists.json")

    public init(xmlURL: URL = Paths.rekordboxXML, stateURL: URL = RekordboxXML.defaultStateURL,
                readTags: @escaping @Sendable ([String]) async throws -> [String: TagRecord] = RekordboxXML.fileTags) {
        self.xmlURL = xmlURL
        self.stateURL = stateURL
        self.readTags = readTags
        if FileManager.default.fileExists(atPath: stateURL.path) {
            if let d = try? Data(contentsOf: stateURL), let p = try? JSONDecoder().decode([Playlist].self, from: d) {
                playlists = p
            } else {
                unreadable = true
            }
        }
    }

    public static func fileTags(_ paths: [String]) async throws -> [String: TagRecord] {
        var tags: [String: TagRecord] = [:]
        try await Tagger.read(paths) { tags[$0.path] = $0 }
        return tags
    }

    public func saved() -> [Playlist] { playlists }

    private func saveState() throws {
        guard !unreadable else {
            throw ResolveError.engine("Crate's saved rekordbox playlists can't be read, so they were left untouched (\(stateURL.path))")
        }
        try JSONEncoder().encode(playlists).write(to: stateURL, options: .atomic)
    }

    /// Points saved playlists at files that were replaced, then rewrites the
    /// XML. Paths that can't be resolved stay in the saved state.
    public func remap(_ moves: [String: String]) async throws {
        let updated = Self.remapped(playlists, moves)
        guard updated.map(\.paths) != playlists.map(\.paths) else { return }
        playlists = updated
        try saveState()
        try await write()
    }

    public static func remapped(_ lists: [Playlist], _ moves: [String: String]) -> [Playlist] {
        lists.map { p in
            var p = p
            p.paths = p.paths.map { path in
                var cur = path
                var seen: Set<String> = [path]
                // Follow chains (a → b → c) without looping.
                while let next = moves[cur], seen.insert(next).inserted { cur = next }
                return cur
            }
            return p
        }
    }

    public static func playlistName(_ title: String, date: Date = Date()) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return "\(f.string(from: date)) – \(title)"
    }

    /// Adds or replaces the playlist for a batch, then rewrites the XML.
    public func upsert(id: UUID, name: String, paths: [String]) async throws {
        // Same link queued twice on one day updates the same playlist.
        if let i = playlists.firstIndex(where: { $0.id == id || $0.name == name }) {
            playlists[i].paths = paths
            playlists[i].id = id
        } else {
            playlists.append(Playlist(id: id, name: name, paths: paths, created: Date()))
        }
        try saveState()
        try await write()
    }

    /// Drops playlists that share a name, keeping the most recent one.
    public func dedupeByName() async throws {
        var seen = Set<String>()
        playlists = playlists.reversed().filter { seen.insert($0.name).inserted }.reversed()
        try saveState()
        try await write()
    }

    /// One write at a time; a change made during a write triggers another,
    /// so an older snapshot can never land last.
    public func write() async throws {
        if writing { writeAgain = true; return }
        writing = true
        defer { writing = false }
        repeat {
            writeAgain = false
            try await writeOnce()
        } while writeAgain
    }

    private func writeOnce() async throws {
        let fm = FileManager.default
        let live = playlists.map { p in Playlist(id: p.id, name: p.name, paths: p.paths.filter { fm.fileExists(atPath: $0) }, created: p.created) }
        var order: [String] = []
        var seen = Set<String>()
        for p in live { for path in p.paths where seen.insert(path).inserted { order.append(path) } }

        // XML metadata comes from the files' own tags, so the two always match.
        let tags = try await readTags(order)

        var trackIDs: [String: Int] = [:]
        var x = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<DJ_PLAYLISTS Version=\"1.0.0\">\n"
        x += "  <PRODUCT Name=\"Crate\" Version=\"0.1.0\" Company=\"\"/>\n"
        x += "  <COLLECTION Entries=\"\(order.count)\">\n"
        for (i, path) in order.enumerated() {
            let id = i + 1
            trackIDs[path] = id
            let t = tags[path]
            var attrs: [(String, String)] = [
                ("TrackID", String(id)),
                ("Name", t?.title ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent),
                ("Artist", t?.artist ?? ""),
                ("Album", t?.album ?? ""),
                ("Genre", t?.genre ?? ""),
                ("Kind", Self.kind(for: path)),
                ("Size", t?.size.map(String.init) ?? ""),
                ("TotalTime", t?.duration.map { String(Int($0.rounded())) } ?? ""),
                ("Year", t?.date.map { String($0.prefix(4)) } ?? ""),
                ("BitRate", t?.bitrate.map { String($0 / 1000) } ?? ""),
                ("SampleRate", t?.sample_rate.map(String.init) ?? ""),
                ("Comments", t?.comment ?? ""),
                ("Location", Self.location(for: path)),
            ]
            if let n = t?.track, !n.isEmpty { attrs.append(("TrackNumber", n)) }
            if let d = t?.disc, !d.isEmpty { attrs.append(("DiscNumber", d)) }
            x += "    <TRACK " + attrs.map { "\($0.0)=\"\(Self.escape($0.1))\"" }.joined(separator: " ") + "/>\n"
        }
        x += "  </COLLECTION>\n  <PLAYLISTS>\n"
        x += "    <NODE Type=\"0\" Name=\"ROOT\" Count=\"1\">\n"
        x += "      <NODE Type=\"0\" Name=\"Inbox\" Count=\"\(live.count)\">\n"
        for p in live.sorted(by: { $0.created > $1.created }) {
            x += "        <NODE Name=\"\(Self.escape(p.name))\" Type=\"1\" KeyType=\"0\" Entries=\"\(p.paths.count)\">\n"
            for path in p.paths { if let id = trackIDs[path] { x += "          <TRACK Key=\"\(id)\"/>\n" } }
            x += "        </NODE>\n"
        }
        x += "      </NODE>\n    </NODE>\n  </PLAYLISTS>\n</DJ_PLAYLISTS>\n"
        try x.write(to: xmlURL, atomically: true, encoding: .utf8)
    }

    /// rekordbox expects file://localhost/ URLs with the path percent-encoded
    /// (UTF-8), keeping only unreserved characters and "/".
    public static func location(for path: String) -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~/")
        return "file://localhost" + (path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path)
    }

    static func kind(for path: String) -> String {
        switch URL(fileURLWithPath: path).pathExtension.lowercased() {
        case "mp3": "MP3 File"
        case "m4a", "mp4", "aac", "alac": "M4A File"
        case "aif", "aiff": "AIFF File"
        case "wav": "WAV File"
        case "flac": "FLAC File"
        default: "Audio File"
        }
    }

    static func escape(_ s: String) -> String {
        var o = ""
        for ch in s.unicodeScalars {
            switch ch {
            case "&": o += "&amp;"
            case "<": o += "&lt;"
            case ">": o += "&gt;"
            case "\"": o += "&quot;"
            case "'": o += "&apos;"
            case "\n": o += "&#10;"
            case "\r": o += "&#13;"
            case "\t": o += "&#9;"
            default:
                // XML 1.0 forbids most control characters even when escaped.
                if ch.value < 0x20 { continue }
                o.unicodeScalars.append(ch)
            }
        }
        return o
    }
}
