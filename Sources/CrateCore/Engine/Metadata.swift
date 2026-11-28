import Foundation

/// Source metadata, resolved before any audio is downloaded. This is what the
/// file is tagged with and what the library index is checked against.
public struct TrackMetadata: Codable, Hashable, Sendable {
    public var title: String
    public var artists: [String]
    public var album: String?
    public var albumArtist: String?
    public var trackNumber: Int?
    public var trackTotal: Int?
    public var discNumber: Int?
    public var discTotal: Int?
    public var year: String?
    public var date: String?
    public var genre: String?
    public var isrc: String?
    public var duration: Double?
    public var artworkURL: URL?
    public var sourceURL: String
    public var source: SourceKind
    /// Platform track ID (Spotify ID, SoundCloud numeric ID) for archive files.
    public var sourceID: String?
    /// Spotify track Crate downloads through when the source has no audio
    /// of its own (Apple Music). Metadata still comes from the source.
    public var matchURL: String?
    /// spotDL's own JSON for this song, so downloads skip a second Spotify lookup.
    public var spotdlJSON: String?
    /// Album or playlist name when this track came from a collection link.
    public var listName: String?

    public var displayArtist: String { artists.joined(separator: ", ") }

    /// Title as tagged: version/mix name in parentheses. Spotify writes
    /// "Song - Extended Mix"; Crate tags "Song (Extended Mix)".
    public var taggedTitle: String {
        guard source == .spotify || source == .appleMusic,
              let r = title.range(of: " - ", options: .backwards) else { return title }
        let base = title[..<r.lowerBound], suffix = title[r.upperBound...]
        guard !suffix.isEmpty, !base.isEmpty else { return title }
        return "\(base) (\(suffix))"
    }

    public init(title: String, artists: [String], sourceURL: String, source: SourceKind) {
        self.title = title
        self.artists = artists
        self.sourceURL = sourceURL
        self.source = source
    }
}

public enum ResolveError: LocalizedError, Sendable {
    case rateLimited(retryAfter: Int?, output: String)
    case notFound(String)
    case engine(String)

    public var errorDescription: String? {
        switch self {
        case .rateLimited(let s, _): "Spotify rate limit\(s.map { " (retry after \($0) s)" } ?? "")"
        case .notFound(let s): s
        case .engine(let s): s
        }
    }
}

enum Spotify429 {
    /// spotDL/spotipy print "Retry-After: 86400" or "retry after 86400 seconds"
    /// when Spotify throttles. Returns nil if the output is not a 429.
    static func parse(_ text: String) -> ResolveError? {
        let lower = text.lowercased()
        guard lower.contains("429") || lower.contains("rate limit") || lower.contains("too many requests") else { return nil }
        var secs: Int?
        if let re = try? NSRegularExpression(pattern: #"retry[- ]after[^0-9]{0,4}(\d+)"#, options: .caseInsensitive),
           let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let r = Range(m.range(at: 1), in: text) { secs = Int(text[r]) }
        return .rateLimited(retryAfter: secs, output: text)
    }
}

public enum SpotifyResolver {
    /// Uses `spotdl save`, which fetches metadata only (no audio).
    public static func resolve(_ link: DetectedLink, handle: ProcessHandle?, log: @escaping @Sendable (String) -> Void) async throws -> [TrackMetadata] {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("crate-\(UUID().uuidString).spotdl")
        defer { try? FileManager.default.removeItem(at: tmp) }
        func attempt(official: Bool) async throws -> ProcessResult {
            try? FileManager.default.removeItem(at: tmp)
            var args = ["save", link.url.absoluteString, "--save-file", tmp.path, "--log-level", "INFO", "--simple-tui", "--max-retries", "2"]
            args += SpotdlOptions.authArgs(official: official)
            return try await ProcessRunner.run(Paths.spotdl.path, args, handle: handle) { line, _ in log(line) }
        }
        var r = try await attempt(official: false)
        if let rl = Spotify429.parse(r.combined), !FileManager.default.fileExists(atPath: tmp.path) { throw rl }
        if !(r.succeeded && FileManager.default.fileExists(atPath: tmp.path)) && SpotdlOptions.hasCredentials {
            // Default mode couldn't read it: fall back to the official API with your developer app.
            log("spotDL's default mode failed; retrying with the official Spotify API")
            r = try await attempt(official: true)
            if let rl = Spotify429.parse(r.combined), !FileManager.default.fileExists(atPath: tmp.path) { throw rl }
        }
        guard r.succeeded, let data = try? Data(contentsOf: tmp) else {
            var msg = "spotDL could not read this link."
            if link.kind == .playlist {
                msg += SpotdlOptions.hasCredentials
                    ? " The official API only returns playlists you own or collaborate on: save a copy of this playlist to your Spotify library, then retry with the copy's link."
                    : " Add your Spotify developer app in Settings so Crate can fall back to the official API."
            }
            throw ResolveError.engine(msg + "\n" + r.combined.split(separator: "\n").suffix(5).joined(separator: "\n"))
        }
        guard let arr = try JSONSerialization.jsonObject(with: data) as? [[String: Any]], !arr.isEmpty else {
            throw ResolveError.notFound("spotDL returned no tracks for this link.")
        }
        return arr.map(map)
    }

    static func map(_ j: [String: Any]) -> TrackMetadata {
        let url = (j["url"] as? String) ?? ""
        var m = TrackMetadata(
            title: (j["name"] as? String) ?? "Unknown",
            artists: (j["artists"] as? [String]) ?? [(j["artist"] as? String) ?? "Unknown"],
            sourceURL: url,
            source: .spotify
        )
        m.album = j["album_name"] as? String
        m.albumArtist = j["album_artist"] as? String
        m.trackNumber = j["track_number"] as? Int
        m.trackTotal = j["tracks_count"] as? Int
        m.discNumber = j["disc_number"] as? Int
        m.discTotal = j["disc_count"] as? Int
        m.date = j["date"] as? String
        if let y = j["year"] as? Int { m.year = String(y) } else { m.year = m.date.map { String($0.prefix(4)) } }
        if let g = (j["genres"] as? [String])?.first(where: { !$0.isEmpty }) { m.genre = g.capitalized }
        m.isrc = (j["isrc"] as? String).flatMap { $0.isEmpty ? nil : $0.uppercased() }
        if let d = j["duration"] as? Double { m.duration = d } else if let d = j["duration"] as? Int { m.duration = Double(d) }
        m.artworkURL = (j["cover_url"] as? String).flatMap(URL.init(string:))
        m.sourceID = j["song_id"] as? String
        m.listName = (j["list_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        if let data = try? JSONSerialization.data(withJSONObject: [j]) { m.spotdlJSON = String(data: data, encoding: .utf8) }
        return m
    }
}

public enum SoundCloudResolver {
    /// Uses `yt-dlp -J` (metadata only). scdl has no metadata-only mode.
    public static func resolve(_ link: DetectedLink, handle: ProcessHandle?, log: @escaping @Sendable (String) -> Void) async throws -> [TrackMetadata] {
        let args = ["-J", "--no-warnings", "--no-progress", "--flat-playlist", link.url.absoluteString]
        let r = try await ProcessRunner.run(Paths.ytdlp.path, args, handle: handle) { line, isErr in if isErr { log(line) } }
        guard r.succeeded, let data = r.stdout.data(using: .utf8),
              let j = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ResolveError.engine("Could not read SoundCloud metadata.\n" + r.stderr.split(separator: "\n").suffix(4).joined(separator: "\n"))
        }
        if (j["_type"] as? String) == "playlist" {
            throw ResolveError.notFound("SoundCloud sets are coming in Phase 2.")
        }
        return [map(j, fallbackURL: link.canonical)]
    }

    static func map(_ j: [String: Any], fallbackURL: String) -> TrackMetadata {
        let rawTitle = (j["title"] as? String) ?? "Unknown"
        let uploader = (j["uploader"] as? String) ?? (j["channel"] as? String) ?? "Unknown"
        var artists = [uploader]
        var title = rawTitle
        // SoundCloud uploads are often titled "Artist - Title". yt-dlp's
        // artist/track fields just mirror uploader/title, so split the title.
        if let r = rawTitle.range(of: " - ") {
            let left = rawTitle[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
            let right = rawTitle[r.upperBound...].trimmingCharacters(in: .whitespaces)
            if !left.isEmpty, !right.isEmpty { artists = [left]; title = right }
        } else if let a = j["artist"] as? String, !a.isEmpty {
            artists = [a]
        }
        let page = (j["webpage_url"] as? String).flatMap(URL.init(string:)).map(LinkDetector.canonical) ?? fallbackURL
        var m = TrackMetadata(title: title, artists: artists, sourceURL: page, source: .soundcloud)
        m.duration = (j["duration"] as? Double) ?? (j["duration"] as? Int).map(Double.init)
        m.genre = (j["genre"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (j["genres"] as? [String])?.first
        if let d = j["upload_date"] as? String, d.count == 8 {
            m.year = String(d.prefix(4))
            m.date = "\(d.prefix(4))-\(d.dropFirst(4).prefix(2))-\(d.suffix(2))"
        }
        m.sourceID = (j["id"] as? String) ?? (j["id"] as? Int).map(String.init)
        m.album = title
        m.albumArtist = artists.first
        if let thumbs = j["thumbnails"] as? [[String: Any]] {
            // Prefer SoundCloud's "original" artwork, otherwise the widest.
            let best = thumbs.first(where: { ($0["id"] as? String) == "original" })
                ?? thumbs.max(by: { (($0["width"] as? Int) ?? 0) < (($1["width"] as? Int) ?? 0) })
            m.artworkURL = (best?["url"] as? String).flatMap(URL.init(string:))
        } else if let t = j["thumbnail"] as? String {
            m.artworkURL = URL(string: t)
        }
        return m
    }
}

/// Shared spotDL arguments.
public enum SpotdlOptions {
    public static var hasCredentials: Bool {
        !(Keychain.get("spotify-client-id") ?? "").isEmpty && !(Keychain.get("spotify-client-secret") ?? "").isEmpty
    }

    /// Default mode needs no credentials. The official API uses the client
    /// ID and secret from the Keychain.
    static func authArgs(official: Bool = false) -> [String] {
        guard official, let id = Keychain.get("spotify-client-id"), let secret = Keychain.get("spotify-client-secret") else { return [] }
        return ["--use-official-api", "--client-id", id, "--client-secret", secret]
    }
}
