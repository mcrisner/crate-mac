import Foundation

/// Apple Music links: metadata only, from Apple's public iTunes Lookup API.
/// Audio is never downloaded from Apple; the matched Spotify track (found via
/// song.link/Odesli) or a text search feeds spotDL instead.
public enum AppleMusicResolver {
    public static func resolve(_ link: DetectedLink, log: @escaping @Sendable (String) -> Void) async throws -> [TrackMetadata] {
        if link.kind == .playlist { return try await resolvePlaylist(link, log: log) }
        guard link.kind == .track || link.kind == .album else {
            throw ResolveError.notFound("Unsupported Apple Music link")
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
        let albumName = (results.first { ($0["wrapperType"] as? String) == "collection" }?["collectionName"] as? String)
        var metas = songs.map { s -> TrackMetadata in
            var m = map(s, link: link)
            if link.kind == .album { m.listName = albumName ?? m.album }
            return m
        }
        if metas.count == 1 {
            metas[0].matchURL = await spotifyMatch(for: link.url, log: log)
        }
        return metas
    }

    /// Apple's public API has no playlist endpoint without a developer token.
    /// The public playlist page embeds every song's Apple ID; Crate reads the
    /// IDs from it and gets each song's metadata from the lookup API.
    static func resolvePlaylist(_ link: DetectedLink, log: @escaping @Sendable (String) -> Void) async throws -> [TrackMetadata] {
        var req = URLRequest(url: link.url)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: req)
        let html = String(decoding: data, as: UTF8.self)
        guard let r = html.range(of: #"(?s)id="serialized-server-data">(.*?)</script>"#, options: .regularExpression) else {
            throw ResolveError.engine("Could not read this Apple Music playlist page (is it public?)")
        }
        let blob = String(html[r]).replacingOccurrences(of: #"^id="serialized-server-data">"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "</script>", with: "")
        let json = try JSONSerialization.jsonObject(with: Data(blob.utf8))
        var ids: [String] = []
        var declared: Int?
        func walk(_ o: Any) {
            if let d = o as? [String: Any] {
                if let c = d["trackCount"] as? Int { declared = max(declared ?? 0, c) }
                if let cd = d["contentDescriptor"] as? [String: Any], (cd["kind"] as? String) == "song",
                   let idents = cd["identifiers"] as? [String: Any], let id = idents["storeAdamID"] as? String {
                    if !ids.contains(id) { ids.append(id) }
                    return
                }
                d.values.forEach(walk)
            } else if let a = o as? [Any] { a.forEach(walk) }
        }
        walk(json)
        guard !ids.isEmpty else { throw ResolveError.notFound("This Apple Music playlist page lists no songs") }
        var name = "Apple Music playlist"
        if let t = html.range(of: #"<meta name="apple:title" content="([^"]*)""#, options: .regularExpression) {
            name = String(html[t]).replacingOccurrences(of: #"^<meta name="apple:title" content=""#, with: "", options: .regularExpression)
                .dropLast().replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&quot;", with: "\"")
        }
        log("Apple playlist \"\(name)\": \(ids.count) songs on the page\(declared.map { " (playlist says \($0))" } ?? "")")
        let comps = link.url.pathComponents.filter { $0 != "/" }
        let country = comps.first.flatMap { $0.count == 2 ? $0 : nil } ?? "us"
        var byID: [String: [String: Any]] = [:]
        for chunk in stride(from: 0, to: ids.count, by: 150).map({ Array(ids[$0..<min($0 + 150, ids.count)]) }) {
            let u = URL(string: "https://itunes.apple.com/lookup?id=\(chunk.joined(separator: ","))&country=\(country)")!
            let (d, _) = try await URLSession.shared.data(from: u)
            let res = ((try JSONSerialization.jsonObject(with: d) as? [String: Any])?["results"] as? [[String: Any]]) ?? []
            for s in res { if let id = s["trackId"] as? Int { byID[String(id)] = s } }
        }
        let metas: [TrackMetadata] = ids.compactMap { id in
            guard let s = byID[id] else { log("Apple lookup has no metadata for song \(id); skipped"); return nil }
            var m = map(s, link: link)
            m.listName = name
            return m
        }
        if let declared, declared > ids.count {
            log("Warning: the page only listed \(ids.count) of \(declared) songs")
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
        guard let key = Keychain.get("odesli-api-key"), !key.isEmpty else {
            log("No song.link API key; spotDL will search by artist and title")
            return nil
        }
        var c = URLComponents(string: "https://api.song.link/v1-alpha.1/links")!
        c.queryItems = [URLQueryItem(name: "url", value: url.absoluteString), URLQueryItem(name: "songIfSingle", value: "true"), URLQueryItem(name: "key", value: key)]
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
