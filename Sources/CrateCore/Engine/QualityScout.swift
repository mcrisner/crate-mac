import Foundation

/// Looks for a better-sounding source than spotDL's YouTube Music match
/// before downloading a Spotify or Apple Music track.
///
/// What's reachable without purchases: YouTube Music serves AAC 128 kbps
/// (256 with a Premium cookies file). The artist's own SoundCloud upload is
/// often AAC 160, and sometimes offers the original file (WAV/AIFF/FLAC) for
/// download. Crate only switches when the SoundCloud upload is clearly the
/// same recording (same artist, same title and version, length within 3 s)
/// and its best format beats the YouTube Music ceiling. Nothing is ever
/// converted up.
public enum QualityScout {
    public struct Pick: Sendable, Codable, Hashable {
        public let url: String
        public let format: String     // yt-dlp format selector
        public let label: String      // "SoundCloud original (WAV)" / "SoundCloud AAC 160"
        public let score: Int
        public init(url: String, format: String, label: String, score: Int) {
            self.url = url; self.format = format; self.label = label; self.score = score
        }
    }

    /// Rough quality score: kbps for lossy, 1411 for lossless originals.
    public static var youtubeMusicCeiling: Int {
        if let c = AppSettings.cookiesFile, FileManager.default.fileExists(atPath: c.path) { return 256 }
        return 128
    }

    /// `baseline` is the score to beat (defaults to the YouTube Music
    /// ceiling); `margin` is how much better a pick must be.
    public static func findBetter(for meta: TrackMetadata, baseline: Int? = nil, margin: Int = 1, trustArtists: Bool = true,
                                  handle: ProcessHandle?, log: @escaping @Sendable (String) -> Void) async -> Pick? {
        try? await search(for: meta, baseline: baseline, margin: margin, trustArtists: trustArtists, handle: handle, log: log)
    }

    /// Like `findBetter`, but a search that couldn't run throws instead of
    /// looking like "nothing better found".
    public static func search(for meta: TrackMetadata, baseline: Int? = nil, margin: Int = 1, trustArtists: Bool = true,
                              lengthWindow: Double? = nil, handle: ProcessHandle?, log: @escaping @Sendable (String) -> Void) async throws -> Pick? {
        guard let duration = meta.duration else { return nil }
        let ceiling = baseline ?? youtubeMusicCeiling
        let wanted = Normalizer.keys(title: meta.title, artists: meta.artists, trustArtists: trustArtists)
        let artistTokens = Normalizer.artistTokens(meta.artists)
        let q = "\(meta.artists.first ?? meta.displayArtist) \(meta.taggedTitle)"
        let r = try await ProcessRunner.runChecked(Paths.ytdlp.path, ["--flat-playlist", "-J", "--no-warnings", "scsearch8:\(q)"], handle: handle)
        guard let j = try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8)) as? [String: Any],
              let entries = j["entries"] as? [[String: Any]] else { throw ResolveError.engine("SoundCloud search gave no readable answer") }

        // Same recording: length within the duplicate tolerance (Settings), uploader is one of the artists,
        // and the title (with its version label) matches.
        let matches = entries.filter { e in
            guard let d = (e["duration"] as? Double) ?? (e["duration"] as? Int).map(Double.init), abs(d - duration) <= (lengthWindow ?? max(3, AppSettings.durationTolerance)),
                  let title = e["title"] as? String, let uploader = e["uploader"] as? String else { return false }
            guard !Normalizer.artistTokens([uploader]).isDisjoint(with: artistTokens) else { return false }
            let theirs = Normalizer.keys(title: title, artists: [uploader], trustArtists: false)
            return wanted.contains { w in theirs.contains { w.matches($0) } }
        }
        guard let best = matches.first, let url = best["url"] as? String else {
            log("Quality: no official SoundCloud upload found")
            return nil
        }

        // Inspect what that upload actually offers.
        let d = try await ProcessRunner.runChecked(Paths.ytdlp.path, ["-J", "--no-warnings", url], handle: handle)
        guard let info = try? JSONSerialization.jsonObject(with: Data(d.stdout.utf8)) as? [String: Any],
              let formats = info["formats"] as? [[String: Any]] else { throw ResolveError.engine("SoundCloud gave no formats for this track") }
        let page = (info["webpage_url"] as? String) ?? url
        var pick: Pick?
        for f in formats {
            let id = (f["format_id"] as? String) ?? ""
            let ext = ((f["ext"] as? String) ?? "").lowercased()
            let abr = (f["abr"] as? Double).map { Int($0) } ?? (f["abr"] as? Int) ?? 0
            var candidate: Pick?
            if id == "download" {
                let lossless = ["wav", "aiff", "aif", "flac", "alac"].contains(ext)
                candidate = Pick(url: page, format: "download", label: "SoundCloud original (\(ext.uppercased()))", score: lossless ? 1411 : max(abr, 192))
            } else if (f["acodec"] as? String)?.hasPrefix("mp4a") == true || ext == "m4a" || ext == "mp3" {
                candidate = Pick(url: page, format: id, label: "SoundCloud \(ext == "mp3" ? "MP3" : "AAC") \(abr)", score: abr)
            }
            if let c = candidate, c.score > (pick?.score ?? 0) { pick = c }
        }
        guard let pick else { return nil }
        if pick.score >= ceiling + margin {
            log("Quality: \(pick.label) from the artist's SoundCloud beats \(ceiling) kbps; using it")
            return pick
        }
        log("Quality: SoundCloud upload is \(pick.label); not better than \(ceiling) kbps")
        return nil
    }

    /// Downloads a pick with the exact format chosen, no re-encoding.
    public static func download(_ pick: Pick, into dir: URL, handle: ProcessHandle?,
                                progress: @escaping @Sendable (Double) -> Void, log: @escaping @Sendable (String) -> Void) async throws -> DownloadResult {
        var args = ["-f", "\(pick.format)/bestaudio[acodec^=mp4a]/bestaudio", "--no-playlist", "--no-warnings", "--newline",
                    "-o", dir.appendingPathComponent("download.%(ext)s").path, pick.url]
        if let ffmpeg = Paths.tool("ffmpeg") { args += ["--ffmpeg-location", ffmpeg] }
        let r = try await ProcessRunner.run(Paths.ytdlp.path, args, handle: handle) { line, _ in
            log(line)
            if let p = Downloaders.percent(in: line) { progress(p) }
        }
        if let f = Downloaders.audioFiles(in: dir).first { return DownloadResult(file: f, matchedURL: pick.url) }
        if let rl = RateLimit.error(in: r.combined) { throw rl }
        throw DownloadError.engine("yt-dlp could not download \(pick.url)\n" + r.combined.split(separator: "\n").suffix(4).joined(separator: "\n"))
    }
}
