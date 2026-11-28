import Foundation

/// A quick, lightweight description of a pasted link (a second or less),
/// so the paste field can show what a link points to before it is queued.
public struct LinkPreview: Sendable, Hashable {
    public var title: String
    public var subtitle: String?
    public var detail: String?        // "Playlist · 128 tracks"
    public var artworkURL: URL?
}

public enum LinkPreviewer {
    public static func fetch(_ link: DetectedLink) async throws -> LinkPreview {
        switch link.source {
        case .spotify: return try await spotify(link)
        case .soundcloud: return try await oembed("https://soundcloud.com/oembed?format=json&url=", link, kind: link.kind == .set ? "Set" : "Track")
        case .youtube: return try await oembed("https://www.youtube.com/oembed?format=json&url=", link, kind: link.kind == .playlist ? "Playlist" : "Video")
        case .appleMusic: return try await apple(link)
        case .bandcamp: return try await pageMeta(link, kind: link.kind == .album ? "Album" : "Track")
        }
    }

    static func get(_ url: URL) async throws -> Data {
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw ResolveError.notFound(code == 404 ? "Link not found" : "Couldn't load link (HTTP \(code))") }
        return data
    }

    /// Spotify's embed page carries the name, owner/artist, cover and up to
    /// 100 tracks, without any login.
    static func spotify(_ link: DetectedLink) async throws -> LinkPreview {
        guard let id = link.platformID else { throw ResolveError.notFound("Not a Spotify link") }
        let html = String(decoding: try await get(URL(string: "https://open.spotify.com/embed/\(link.kind.rawValue)/\(id)")!), as: UTF8.self)
        guard let r = html.range(of: #"(?s)<script id="__NEXT_DATA__" type="application/json">(.*?)</script>"#, options: .regularExpression) else {
            throw ResolveError.notFound("Spotify didn't recognise this link")
        }
        let json = String(html[r]).replacingOccurrences(of: #"^<script id="__NEXT_DATA__" type="application/json">"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "</script>", with: "")
        guard let root = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let entity = (((root["props"] as? [String: Any])?["pageProps"] as? [String: Any])?["state"] as? [String: Any])
                .flatMap({ ($0["data"] as? [String: Any])?["entity"] as? [String: Any] }) else {
            throw ResolveError.notFound("Spotify didn't recognise this link")
        }
        let name = (entity["name"] as? String) ?? (entity["title"] as? String) ?? "Spotify \(link.kind.rawValue)"
        let images = ((entity["visualIdentity"] as? [String: Any])?["image"] as? [[String: Any]]) ?? []
        let art = ((entity["coverArt"] as? [String: Any])?["sources"] as? [[String: Any]])?.first?["url"] as? String
            ?? images.max { (($0["maxWidth"] as? Int) ?? 0) < (($1["maxWidth"] as? Int) ?? 0) }?["url"] as? String
        let artists = (entity["artists"] as? [[String: Any]])?.compactMap { $0["name"] as? String }.joined(separator: ", ")
        var detail = link.kind.rawValue.capitalized
        if link.kind != .track, let tracks = entity["trackList"] as? [Any] {
            detail += " · \(tracks.count >= 100 ? "100+" : String(tracks.count)) tracks"
        } else if let ms = entity["duration"] as? Int, ms > 0 {
            detail += String(format: " · %d:%02d", ms / 60000, (ms / 1000) % 60)
        }
        return LinkPreview(title: name, subtitle: (entity["subtitle"] as? String) ?? artists, detail: detail, artworkURL: art.flatMap(URL.init(string:)))
    }

    static func oembed(_ base: String, _ link: DetectedLink, kind: String) async throws -> LinkPreview {
        let q = link.url.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let d = try await get(URL(string: base + q)!)
        guard let j = try JSONSerialization.jsonObject(with: d) as? [String: Any], let title = j["title"] as? String else {
            throw ResolveError.notFound("Couldn't read this link")
        }
        var t = title, sub = j["author_name"] as? String
        // SoundCloud titles read "Track by Uploader".
        if let s = sub, t.hasSuffix(" by \(s)") { t = String(t.dropLast(s.count + 4)) }
        if sub?.isEmpty == true { sub = nil }
        return LinkPreview(title: t, subtitle: sub, detail: kind, artworkURL: (j["thumbnail_url"] as? String).flatMap(URL.init(string:)))
    }

    static func apple(_ link: DetectedLink) async throws -> LinkPreview {
        if link.kind == .playlist { return try await pageMeta(link, kind: "Playlist") }
        guard let id = link.platformID else { throw ResolveError.notFound("No Apple Music ID in this link") }
        let res = try await AppleSearch.query(["id": id], path: "lookup")
        guard let r = res.first else { throw ResolveError.notFound("Apple Music has no item with this link") }
        let isSong = (r["kind"] as? String) == "song"
        let title = (isSong ? r["trackName"] : r["collectionName"]) as? String ?? "Apple Music"
        let art = (r["artworkUrl100"] as? String).flatMap { URL(string: $0.replacingOccurrences(of: "100x100bb", with: "300x300bb")) }
        var detail = isSong ? "Song" : "Album"
        if !isSong, let n = r["trackCount"] as? Int { detail += " · \(n) tracks" }
        if isSong, let ms = r["trackTimeMillis"] as? Int { detail += String(format: " · %d:%02d", ms / 60000, (ms / 1000) % 60) }
        return LinkPreview(title: title, subtitle: r["artistName"] as? String, detail: detail, artworkURL: art)
    }

    /// Open Graph tags from the page itself (Apple playlists, Bandcamp).
    static func pageMeta(_ link: DetectedLink, kind: String) async throws -> LinkPreview {
        let html = String(decoding: try await get(link.url), as: UTF8.self)
        func meta(_ prop: String) -> String? {
            guard let r = html.range(of: #"<meta (property|name)="\#(prop)" content="([^"]*)""#, options: .regularExpression) else { return nil }
            let tag = String(html[r])
            guard let c = tag.range(of: #"content=""#) else { return nil }
            return String(tag[c.upperBound...].dropLast())
                .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&quot;", with: "\"")
        }
        guard let title = meta("apple:title") ?? meta("og:title") else { throw ResolveError.notFound("Couldn't read this page") }
        var sub: String?
        if let og = meta("og:title"), let r = og.range(of: " by ") {
            sub = String(og[r.upperBound...]).replacingOccurrences(of: " on Apple Music", with: "")
        }
        return LinkPreview(title: title, subtitle: sub, detail: kind, artworkURL: meta("og:image").flatMap(URL.init(string:)))
    }
}
