import Foundation

/// What went wrong, read from an engine's output. Drives which
/// failure-handling step comes next.
public enum FailureKind: String, Sendable {
    case network, rateLimited, noMatch, engine, other

    public static func classify(_ text: String) -> FailureKind {
        let t = text.lowercased()
        if RateLimit.matches(text) { return .rateLimited }
        if t.contains("lookuperror") || t.contains("no results found") || t.contains("no songs found") || t.contains("finished without producing audio") { return .noMatch }
        let net = ["timed out", "timeout", "connectionerror", "connection reset", "temporary failure in name resolution",
                   "max retries exceeded", "502", "503", "504", "network is unreachable", "remote end closed", "ssl"]
        if net.contains(where: t.contains) { return .network }
        if t.contains("traceback") || t.contains("modulenotfounderror") || t.contains("attributeerror") || t.contains("keyerror")
            || t.contains("unable to extract") || t.contains("sign in to confirm") || t.contains("requested format is not available") { return .engine }
        return .other
    }
}

/// An alternative source the user can pick when matching fails.
public struct Candidate: Identifiable, Hashable, Codable, Sendable {
    public var id: String { url }
    public let title: String
    public let channel: String
    public let duration: Double?
    public let url: String
    public let origin: String   // "YouTube", "song.link: SoundCloud", …
}

public enum Recovery {
    /// Top YouTube / YouTube Music results for the track, via yt-dlp search.
    public static func searchCandidates(for meta: TrackMetadata, limit: Int = 5, handle: ProcessHandle?) async -> [Candidate] {
        // Two searches: the full credit, and just the main artist, which often
        // finds the "Topic" upload YouTube Music missed.
        let queries = ["\(meta.displayArtist) - \(meta.taggedTitle)", "\(meta.artists.first ?? meta.displayArtist) \(meta.taggedTitle)"]
        var entries: [[String: Any]] = []
        for q in Array(Set(queries)) {
            guard let r = try? await ProcessRunner.run(Paths.ytdlp.path, ["--flat-playlist", "-J", "--no-warnings", "ytsearch\(limit):\(q)"], handle: handle),
                  r.succeeded, let j = try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8)) as? [String: Any],
                  let found = j["entries"] as? [[String: Any]] else { continue }
            entries += found
        }
        var seen = Set<String>()
        entries = entries.filter { ($0["id"] as? String).map { seen.insert($0).inserted } ?? false }
        // Uploads from the artist's own channel first, then closest length.
        let artist = Normalizer.artistTokens(meta.artists)
        func own(_ e: [String: Any]) -> Bool {
            let ch = ((e["channel"] as? String) ?? (e["uploader"] as? String) ?? "")
                .replacingOccurrences(of: " - Topic", with: "").replacingOccurrences(of: "VEVO", with: "")
            return !ch.isEmpty && !Normalizer.artistTokens([ch]).isDisjoint(with: artist)
        }
        let d = meta.duration ?? 0
        func off(_ e: [String: Any]) -> Double {
            meta.duration == nil ? 0 : abs(((e["duration"] as? Double) ?? (e["duration"] as? Int).map(Double.init) ?? 1e9) - d)
        }
        entries.sort { a, b in
            let oa = own(a), ob = own(b)
            return oa != ob ? oa : off(a) < off(b)
        }
        return entries.prefix(limit).compactMap { e in
            guard let id = e["id"] as? String else { return nil }
            return Candidate(title: (e["title"] as? String) ?? id,
                             channel: (e["channel"] as? String) ?? (e["uploader"] as? String) ?? "",
                             duration: (e["duration"] as? Double) ?? (e["duration"] as? Int).map(Double.init),
                             url: "https://www.youtube.com/watch?v=\(id)", origin: "YouTube")
        }
    }

    /// SoundCloud uploads of the track, the artist's own first, then closest length.
    public static func soundCloudCandidates(for meta: TrackMetadata, limit: Int = 5) async -> [Candidate] {
        guard let r = try? await SoundCloudSearch.search("\(meta.artists.first ?? meta.displayArtist) \(meta.taggedTitle)") else { return [] }
        let artist = Normalizer.artistTokens(meta.artists)
        let d = meta.duration ?? 0
        let sorted = r.tracks.sorted { a, b in
            let oa = !Normalizer.artistTokens(a.artists).isDisjoint(with: artist)
            let ob = !Normalizer.artistTokens(b.artists).isDisjoint(with: artist)
            if oa != ob { return oa }
            return abs((a.duration ?? 1e9) - d) < abs((b.duration ?? 1e9) - d)
        }
        return sorted.prefix(limit).map {
            Candidate(title: $0.title, channel: $0.displayArtist, duration: $0.duration, url: $0.sourceURL, origin: "SoundCloud")
        }
    }

    /// Same track on other platforms via song.link/Odesli. Works without a
    /// key at low volume; an optional key raises the limit.
    public static func odesli(for meta: TrackMetadata, log: (@Sendable (String) -> Void)? = nil) async -> [Candidate] {
        guard let key = Keychain.get("odesli-api-key"), !key.isEmpty else {
            log?("Step 4: song.link now requires an API key; add one in Settings to enable cross-platform lookup")
            return []
        }
        var c = URLComponents(string: "https://api.song.link/v1-alpha.1/links")!
        var q = [URLQueryItem(name: "url", value: meta.sourceURL), URLQueryItem(name: "songIfSingle", value: "true")]
        q.append(URLQueryItem(name: "key", value: key))
        c.queryItems = q
        var req = URLRequest(url: c.url!)
        req.timeoutInterval = 12
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else { log?("Step 4: song.link did not answer"); return [] }
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let links = j["linksByPlatform"] as? [String: [String: Any]] else { return [] }
        let wanted: [(String, String)] = [("soundcloud", "SoundCloud"), ("bandcamp", "Bandcamp"), ("youtube", "YouTube"), ("youtubeMusic", "YouTube Music")]
        return wanted.compactMap { key, label in
            guard let u = links[key]?["url"] as? String else { return nil }
            return Candidate(title: meta.taggedTitle, channel: meta.displayArtist, duration: nil, url: u, origin: "song.link: \(label)")
        }
    }

    /// Downloads any URL yt-dlp understands (YouTube, SoundCloud, Bandcamp…)
    /// as the best audio, without re-encoding. The original link's metadata
    /// is applied afterwards by the normal tag step.
    public static func downloadURL(_ url: String, into dir: URL, handle: ProcessHandle?,
                                   progress: @escaping @Sendable (Double) -> Void, log: @escaping @Sendable (String) -> Void) async throws -> DownloadResult {
        var args = ["-f", "bestaudio[ext=m4a]/bestaudio[acodec^=mp4a]/bestaudio", "--no-playlist", "--no-warnings", "--newline",
                    "-o", dir.appendingPathComponent("download.%(ext)s").path, url]
        if let ffmpeg = Paths.tool("ffmpeg") { args += ["--ffmpeg-location", ffmpeg] }
        if let cookies = AppSettings.cookiesFile, url.contains("youtube"), FileManager.default.fileExists(atPath: cookies.path) {
            args += ["--cookies", cookies.path]
        }
        let r = try await ProcessRunner.run(Paths.ytdlp.path, args, handle: handle) { line, _ in
            log(line)
            if let p = Downloaders.percent(in: line) { progress(p) }
        }
        if let f = Downloaders.audioFiles(in: dir).first { return DownloadResult(file: f, matchedURL: url) }
        if let rl = RateLimit.error(in: r.combined) { throw rl }
        throw DownloadError.engine("yt-dlp could not download \(url)\n" + r.combined.split(separator: "\n").suffix(5).joined(separator: "\n"))
    }

    /// "Update engines": upgrades spotDL, scdl and yt-dlp in Crate's own
    /// environment, and reports the versions afterwards.
    public static func updateEngines(log: @escaping @Sendable (String) -> Void) async throws {
        guard let uv = Paths.tool("uv") else { throw ResolveError.engine("uv is not installed") }
        let args = ["pip", "install", "--upgrade", "--python", Paths.python.path, "spotdl", "scdl", "yt-dlp[default,curl-cffi]", "mutagen"]
        log("$ uv \(args.joined(separator: " "))")
        try await ProcessRunner.runChecked(uv, args, extraEnv: Dependencies.uvEnv) { l, _ in log(l) }
        if Paths.tool("deno") == nil { log("Note: deno is missing; yt-dlp needs it for some YouTube downloads.") }
    }
}
