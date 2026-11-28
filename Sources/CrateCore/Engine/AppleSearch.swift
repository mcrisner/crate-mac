import Foundation

/// Search across Apple's catalog with the public iTunes Search API (no key).
/// Results carry Apple metadata, so a picked track goes through the same
/// path as a pasted Apple Music link: metadata from Apple, audio via spotDL.
public enum AppleSearch {
    public struct Album: Identifiable, Hashable, Sendable {
        public let id: Int
        public let title: String
        public let artist: String
        public let year: String?
        public let trackCount: Int
        public let artworkURL: URL?
        public let url: URL
    }

    public static func ref(_ a: Album) -> CollectionRef {
        CollectionRef(id: String(a.id), kind: .appleAlbum, title: a.title, subtitle: a.artist, year: a.year,
                      trackCount: a.trackCount, artworkURL: a.artworkURL, url: a.url)
    }

    public struct Artist: Identifiable, Hashable, Sendable {
        public let id: Int
        public let name: String
        public let genre: String?
    }

    public struct Results: Sendable {
        public var songs: [TrackMetadata] = []
        public var albums: [Album] = []
        public var artists: [Artist] = []
        public var isEmpty: Bool { songs.isEmpty && albums.isEmpty && artists.isEmpty }
        public init() {}
    }

    public static var country: String { Locale.current.region?.identifier.lowercased() ?? "us" }

    public static func search(_ term: String) async throws -> Results {
        let t = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return Results() }
        async let songs = query(["term": t, "media": "music", "entity": "song", "limit": "25"])
        async let albums = query(["term": t, "media": "music", "entity": "album", "limit": "15"])
        async let artists = query(["term": t, "media": "music", "entity": "musicArtist", "limit": "5"])
        var r = Results()
        r.songs = try await songs.compactMap(song)
        r.albums = try await albums.compactMap(album)
        r.artists = try await artists.compactMap(artist)
        return r
    }

    /// Every track on an album, in disc/track order.
    public static func tracks(ofAlbum id: Int) async throws -> [TrackMetadata] {
        let res = try await query(["id": String(id), "entity": "song", "limit": "200"], path: "lookup")
        let albumName = res.first { ($0["wrapperType"] as? String) == "collection" }?["collectionName"] as? String
        return res.compactMap(song)
            .map { var m = $0; m.listName = albumName ?? m.album; return m }
            .sorted { (($0.discNumber ?? 1), ($0.trackNumber ?? 0)) < (($1.discNumber ?? 1), ($1.trackNumber ?? 0)) }
    }

    /// An artist's albums and singles, newest first.
    public static func albums(ofArtist id: Int) async throws -> [Album] {
        let res = try await query(["id": String(id), "entity": "album", "limit": "100"], path: "lookup")
        return res.compactMap(album).sorted { ($0.year ?? "") > ($1.year ?? "") }
    }

    // MARK: Plumbing

    static func query(_ params: [String: String], path: String = "search") async throws -> [[String: Any]] {
        var c = URLComponents(string: "https://itunes.apple.com/\(path)")!
        c.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) } + [URLQueryItem(name: "country", value: country)]
        var req = URLRequest(url: c.url!)
        req.timeoutInterval = 15
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw ResolveError.engine("Apple search returned HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        return ((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["results"] as? [[String: Any]]) ?? []
    }

    static func song(_ s: [String: Any]) -> TrackMetadata? {
        guard (s["kind"] as? String) == "song", let url = (s["trackViewUrl"] as? String).flatMap(URL.init(string:)),
              let link = LinkDetector.parse(url.absoluteString) else { return nil }
        return AppleMusicResolver.map(s, link: link)
    }

    static func album(_ a: [String: Any]) -> Album? {
        guard (a["wrapperType"] as? String) == "collection", let id = a["collectionId"] as? Int,
              let url = (a["collectionViewUrl"] as? String).flatMap(URL.init(string:)) else { return nil }
        let art = (a["artworkUrl100"] as? String).flatMap { URL(string: $0.replacingOccurrences(of: "100x100bb", with: "600x600bb")) }
        return Album(id: id, title: (a["collectionName"] as? String) ?? "Untitled", artist: (a["artistName"] as? String) ?? "",
                     year: (a["releaseDate"] as? String).map { String($0.prefix(4)) }, trackCount: (a["trackCount"] as? Int) ?? 0,
                     artworkURL: art, url: url)
    }

    static func artist(_ a: [String: Any]) -> Artist? {
        guard let id = a["artistId"] as? Int, let name = a["artistName"] as? String else { return nil }
        return Artist(id: id, name: name, genre: a["primaryGenreName"] as? String)
    }
}
