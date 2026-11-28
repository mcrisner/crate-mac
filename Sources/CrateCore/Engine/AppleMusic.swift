import Foundation

/// Apple Music links: metadata only, from Apple's public iTunes Lookup API.
/// Audio is never downloaded from Apple; the matched Spotify track (found via
/// song.link/Odesli) or a text search feeds spotDL instead.
public enum AppleMusicResolver {
    public static func resolve(_ link: DetectedLink, log: @escaping @Sendable (String) -> Void) async throws -> [TrackMetadata] {
        guard link.kind == .track || link.kind == .album else {
            throw ResolveError.notFound("Apple Music playlists aren't supported: Apple's public API doesn't list playlist tracks. Use the album or song link, or the same playlist on Spotify.")
        }
        guard let id = link.platformID, Int(id) != nil else { throw ResolveError.notFound("No Apple Music ID in this link") }
        let comps = link.url.pathComponents.filter { $0 != "/" }
        let country = comps.first.flatMap { $0.count == 2 ? $0 : nil } ?? "us"
        let entity = link.kind == .album ? "&entity=song" : ""
        let lookup = URL(string: "https://itunes.apple.com/lookup?id=\(id)&country=\(country)\(entity)")!
        log("Apple lookup: \(lookup.absoluteString)")
        let (data, resp) = try await URLSession.shared.data(from: lookup)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let j = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = j["results"] as? [[String: Any]] else {
            throw ResolveError.engine("Apple's lookup API did not answer")
        }
        let songs = results.filter { ($0["kind"] as? String) == "song" }
        guard !songs.isEmpty else { throw ResolveError.notFound("Apple Music returned no songs for this link") }
        var metas = songs.map { map($0, link: link) }
        if metas.count == 1 {
            metas[0].matchURL = await spotifyMatch(for: link.url, log: log)
        }
        return metas
    }

    static func map(_ s: [String: Any], link: DetectedLink) -> TrackMetadata {
        let trackURL = (s["trackViewUrl"] as? String).flatMap(URL.init(string:)).map(LinkDetector.canonical) ?? link.canonical
        var m = TrackMetadata(title: (s["trackName"] as? String) ?? "Unknown",
                              artists: [(s["artistName"] as? String) ?? "Unknown"],
                              sourceURL: trackURL, source: .appleMusic)
        m.album = s["collectionName"] as? String
        m.albumArtist = (s["collectionArtistName"] as? String) ?? (s["artistName"] as? String)
        m.trackNumber = s["trackNumber"] as? Int
        m.trackTotal = s["trackCount"] as? Int
        m.discNumber = s["discNumber"] as? Int
        m.discTotal = s["discCount"] as? Int
        if let r = s["releaseDate"] as? String { m.date = String(r.prefix(10)); m.year = String(r.prefix(4)) }
        m.genre = s["primaryGenreName"] as? String
        if let ms = s["trackTimeMillis"] as? Int { m.duration = Double(ms) / 1000 }
        if let art = s["artworkUrl100"] as? String {
            // Apple's image CDN renders any size; 3000 px is the original.
            m.artworkURL = URL(string: art.replacingOccurrences(of: "100x100bb", with: "3000x3000bb"))
        }
        m.sourceID = (s["trackId"] as? Int).map(String.init)
        return m
    }

    /// Same track on Spotify via song.link (no key needed at low volume).
    static func spotifyMatch(for url: URL, log: @escaping @Sendable (String) -> Void) async -> String? {
        var c = URLComponents(string: "https://api.song.link/v1-alpha.1/links")!
        c.queryItems = [URLQueryItem(name: "url", value: url.absoluteString), URLQueryItem(name: "songIfSingle", value: "true")]
        var req = URLRequest(url: c.url!)
        req.timeoutInterval = 12
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let links = j["linksByPlatform"] as? [String: Any],
              let sp = links["spotify"] as? [String: Any],
              let u = sp["url"] as? String, let parsed = LinkDetector.parse(u), parsed.kind == .track else {
            log("song.link found no Spotify match; spotDL will search by artist and title")
            return nil
        }
        log("song.link match: \(parsed.canonical)")
        return parsed.canonical
    }
}
