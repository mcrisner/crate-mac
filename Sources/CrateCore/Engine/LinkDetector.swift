import Foundation

public enum SourceKind: String, Codable, Sendable, CaseIterable {
    case spotify, soundcloud, appleMusic, youtube, bandcamp

    public var label: String {
        switch self {
        case .spotify: "Spotify"
        case .soundcloud: "SoundCloud"
        case .appleMusic: "Apple Music"
        case .youtube: "YouTube"
        case .bandcamp: "Bandcamp"
        }
    }
}

public enum LinkKind: String, Codable, Sendable {
    case track, album, playlist, set, unknown
    public var isCollection: Bool { self == .album || self == .playlist || self == .set }
}

public struct DetectedLink: Hashable, Codable, Sendable {
    public init(url: URL, source: SourceKind, kind: LinkKind, platformID: String?) {
        self.url = url; self.source = source; self.kind = kind; self.platformID = platformID
    }

    public let url: URL
    public let source: SourceKind
    public let kind: LinkKind
    /// Platform ID where the URL contains one (Spotify, Apple Music).
    public let platformID: String?

    /// URL with tracking parameters removed, used as the dedupe key.
    public var canonical: String { LinkDetector.canonical(url) }
}

public enum LinkDetector {
    /// Finds every supported music link in free text (multi-line paste,
    /// dropped text, clipboard). Order is preserved and repeats are dropped.
    public static func detect(in text: String) -> [DetectedLink] {
        var results: [DetectedLink] = []
        var seen = Set<String>()
        for raw in candidates(in: text) {
            guard let link = parse(raw), seen.insert(link.canonical).inserted else { continue }
            results.append(link)
        }
        return results
    }

    static func candidates(in text: String) -> [String] {
        var out: [String] = []
        let pattern = #"(https?://[^\s<>"']+|spotify:(track|album|playlist):[A-Za-z0-9]+)"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            var s = ns.substring(with: m.range)
            while let last = s.last, ").,;]>".contains(last) { s.removeLast() }
            out.append(s)
        }
        return out
    }

    public static func parse(_ raw: String) -> DetectedLink? {
        if raw.hasPrefix("spotify:") {
            let parts = raw.split(separator: ":")
            guard parts.count == 3, let kind = LinkKind(rawValue: String(parts[1])) else { return nil }
            let url = URL(string: "https://open.spotify.com/\(parts[1])/\(parts[2])")!
            return DetectedLink(url: url, source: .spotify, kind: kind, platformID: String(parts[2]))
        }
        guard let url = URL(string: raw), let host = url.host?.lowercased() else { return nil }
        let comps = url.pathComponents.filter { $0 != "/" }

        if host == "open.spotify.com" || host == "play.spotify.com" {
            var c = comps
            if let f = c.first, f.hasPrefix("intl-") { c.removeFirst() }
            guard c.count >= 2 else { return nil }
            let kind: LinkKind
            switch c[0] { case "track": kind = .track; case "album": kind = .album; case "playlist": kind = .playlist; default: return nil }
            return DetectedLink(url: URL(string: "https://open.spotify.com/\(c[0])/\(c[1])")!, source: .spotify, kind: kind, platformID: c[1])
        }

        if host.hasSuffix("soundcloud.com") && host != "on.soundcloud.com" && host != "api.soundcloud.com" {
            guard comps.count >= 2 else { return nil }
            let reserved: Set<String> = ["discover", "stream", "you", "search", "charts", "upload", "settings", "messages"]
            guard !reserved.contains(comps[0]) else { return nil }
            var u = URLComponents(); u.scheme = "https"; u.host = "soundcloud.com"
            if comps.count >= 3, comps[1] == "sets" {
                u.path = "/\(comps[0])/sets/\(comps[2])"
                // Private sets need their share token.
                if comps.count >= 4, comps[3].hasPrefix("s-") { u.path += "/\(comps[3])" }
                return DetectedLink(url: u.url!, source: .soundcloud, kind: .set, platformID: nil)
            }
            let nonTrack: Set<String> = ["tracks", "albums", "sets", "reposts", "likes", "followers", "following", "popular-tracks", "comments"]
            guard !nonTrack.contains(comps[1]) else { return nil }
            u.path = "/\(comps[0])/\(comps[1])"
            // Keep private-share secret tokens (soundcloud.com/user/track/s-XXXX).
            if comps.count >= 3, comps[2].hasPrefix("s-") { u.path += "/\(comps[2])" }
            return DetectedLink(url: u.url!, source: .soundcloud, kind: .track, platformID: nil)
        }
        if host == "on.soundcloud.com" {
            return DetectedLink(url: url, source: .soundcloud, kind: .unknown, platformID: nil)
        }

        if host == "music.apple.com" || host == "geo.music.apple.com" {
            let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            if let songID = q?.first(where: { $0.name == "i" })?.value {
                return DetectedLink(url: url, source: .appleMusic, kind: .track, platformID: songID)
            }
            let kind: LinkKind
            if comps.contains("song") { kind = .track } else if comps.contains("album") { kind = .album } else if comps.contains("playlist") { kind = .playlist } else { return nil }
            return DetectedLink(url: url, source: .appleMusic, kind: kind, platformID: comps.last)
        }

        if host.hasSuffix("youtube.com") || host == "youtu.be" {
            let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            if host == "youtu.be", let id = comps.first {
                return DetectedLink(url: URL(string: "https://www.youtube.com/watch?v=\(id)")!, source: .youtube, kind: .track, platformID: id)
            }
            if let v = q?.first(where: { $0.name == "v" })?.value {
                return DetectedLink(url: URL(string: "https://\(host)/watch?v=\(v)")!, source: .youtube, kind: .track, platformID: v)
            }
            if let list = q?.first(where: { $0.name == "list" })?.value {
                return DetectedLink(url: URL(string: "https://\(host)/playlist?list=\(list)")!, source: .youtube, kind: .playlist, platformID: list)
            }
            return nil
        }

        if host.hasSuffix(".bandcamp.com") {
            guard comps.count >= 2 else { return nil }
            let kind: LinkKind = comps[0] == "track" ? .track : comps[0] == "album" ? .album : .unknown
            guard kind != .unknown else { return nil }
            return DetectedLink(url: URL(string: "https://\(host)/\(comps[0])/\(comps[1])")!, source: .bandcamp, kind: kind, platformID: nil)
        }
        return nil
    }

    /// Lowercased host, no query (except IDs that matter), no trailing slash.
    public static func canonical(_ url: URL) -> String {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        c.scheme = "https"
        var host = (c.host ?? "").lowercased()
        if host.hasPrefix("www.") || host.hasPrefix("m.") { host = String(host.drop(while: { $0 != "." }).dropFirst()) }
        c.host = host
        let keep: Set<String> = ["v", "i", "list"]
        let items = (c.queryItems ?? []).filter { keep.contains($0.name) }
        c.queryItems = items.isEmpty ? nil : items
        c.fragment = nil
        var path = c.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        // Spotify: drop /intl-xx/ so localized links match.
        if host == "open.spotify.com", let r = path.range(of: #"^/intl-[a-z-]+"#, options: .regularExpression) { path.removeSubrange(r) }
        // SoundCloud and Bandcamp slugs are case-insensitive; Spotify and
        // YouTube IDs are not, so only those hosts keep their case.
        if host.hasSuffix("soundcloud.com") || host.hasSuffix("bandcamp.com") { path = path.lowercased() }
        c.path = path
        return c.string ?? url.absoluteString
    }

    /// Pulls every http(s) URL out of a tag value (Comment fields often hold
    /// a description with links, not just the URL).
    public static func urls(inTagText text: String) -> [String] {
        candidates(in: text).filter { $0.hasPrefix("http") }.compactMap { URL(string: $0) }.map(canonical)
    }
}
