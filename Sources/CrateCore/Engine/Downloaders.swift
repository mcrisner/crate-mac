import Foundation

public enum DownloadError: LocalizedError, Sendable {
    case skippedByArchive(String)
    case noAudio(String)
    case engine(String)

    public var errorDescription: String? {
        switch self {
        case .skippedByArchive(let e): "\(e) skipped this track because its archive says it was downloaded before, but it is not in your library."
        case .noAudio(let s): s
        case .engine(let s): s
        }
    }
}

public struct DownloadResult: Sendable {
    public let file: URL
    /// The audio URL the engine actually downloaded (YouTube match, etc).
    public let matchedURL: String?
}

public enum Downloaders {
    static let percentRE = try! NSRegularExpression(pattern: #"(\d{1,3}(?:\.\d+)?)%"#)

    static func percent(in line: String) -> Double? {
        guard let m = percentRE.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let r = Range(m.range(at: 1), in: line), let v = Double(line[r]), v <= 100 else { return nil }
        return v / 100
    }

    static func audioFiles(in dir: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return items.filter { audioExtensions.contains($0.pathExtension.lowercased()) && !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// spotDL: M4A, no bitrate conversion (stream copy), optional YT Music
    /// Premium cookies for 256 kbps AAC.
    public static func spotdl(_ meta: TrackMetadata, query: String? = nil, providers: [String]? = nil, into dir: URL, handle: ProcessHandle?,
                              progress: @escaping @Sendable (Double) -> Void, log: @escaping @Sendable (String) -> Void) async throws -> DownloadResult {
        var target = query ?? meta.sourceURL
        if query == nil, let json = meta.spotdlJSON {
            // Reuse the metadata spotDL already fetched instead of asking Spotify again.
            let file = dir.appendingPathComponent("song.spotdl")
            try json.write(to: file, atomically: true, encoding: .utf8)
            target = file.path
        }
        var args = [
            "download", target,
            "--output", dir.appendingPathComponent("{artists} - {title}.{output-ext}").path,
            "--format", "m4a",
            "--bitrate", "disable",
            "--overwrite", "skip",
            "--archive", Paths.spotdlArchive.path,
            "--threads", "1",
            "--simple-tui",
            "--log-level", "INFO",
            "--print-errors",
            "--max-retries", "2",
        ]
        if let ffmpeg = Paths.tool("ffmpeg") { args += ["--ffmpeg", ffmpeg] }
        if let providers { args += ["--audio"] + providers }
        if let cookies = AppSettings.cookiesFile, FileManager.default.fileExists(atPath: cookies.path) {
            args += ["--cookie-file", cookies.path]
        }
        args += SpotdlOptions.authArgs()

        let matched = LockedBox<String?>(nil)
        let r = try await ProcessRunner.run(Paths.spotdl.path, args, cwd: dir, handle: handle) { line, _ in
            log(line)
            if let p = percent(in: line) { progress(p) }
            if let u = LinkDetector.candidates(in: line).first(where: { $0.contains("youtube.com") || $0.contains("youtu.be") }) {
                matched.value = u
            }
        }
        let files = audioFiles(in: dir)
        if let f = files.first { return DownloadResult(file: f, matchedURL: matched.value) }
        let out = r.combined.lowercased()
        if let rl = RateLimit.error(in: r.combined) { throw rl }
        if out.contains("skipping") && (out.contains("archive") || out.contains("already downloaded")) {
            throw DownloadError.skippedByArchive("spotDL")
        }
        throw DownloadError.noAudio("spotDL finished without producing audio.\n" + r.combined.split(separator: "\n").suffix(6).joined(separator: "\n"))
    }

    /// scdl: original file when the uploader allows downloads (WAV/AIFF/FLAC
    /// kept as-is), otherwise the best stream.
    public static func scdl(_ meta: TrackMetadata, into dir: URL, handle: ProcessHandle?,
                            progress: @escaping @Sendable (Double) -> Void, log: @escaping @Sendable (String) -> Void) async throws -> DownloadResult {
        let args = [
            "-l", meta.sourceURL,
            "--path", dir.path,
            "--original-art",
            "--no-playlist-folder",
            "--download-archive", Paths.scdlArchive.path,
            "--original-name",
            "-c",
        ]
        let r = try await ProcessRunner.run(Paths.scdl.path, args, cwd: dir, handle: handle) { line, _ in
            log(line)
            if let p = percent(in: line) { progress(p) }
        }
        if let f = audioFiles(in: dir).first { return DownloadResult(file: f, matchedURL: meta.sourceURL) }
        let out = r.combined.lowercased()
        if let rl = RateLimit.error(in: r.combined) { throw rl }
        if out.contains("already downloaded") || (out.contains("archive") && out.contains("skip")) {
            throw DownloadError.skippedByArchive("scdl")
        }
        throw DownloadError.noAudio("scdl finished without producing audio.\n" + r.combined.split(separator: "\n").suffix(6).joined(separator: "\n"))
    }

    /// Removes an entry from an engine's archive, so a track Crate discarded
    /// (failed verification, cancelled) can be downloaded again.
    public static func forget(_ meta: TrackMetadata) {
        let (file, keys): (URL, [String]) = switch meta.source {
        case .spotify: (Paths.spotdlArchive, [meta.sourceURL, meta.sourceID].compactMap { $0 })
        case .soundcloud: (Paths.scdlArchive, [meta.sourceID].compactMap { $0 })
        default: (Paths.spotdlArchive, [meta.matchURL].compactMap { $0 })
        }
        guard !keys.isEmpty, let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        let kept = text.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
            !keys.contains(where: { line.contains($0) })
        }
        try? kept.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    }
}

final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ v: T) { _value = v }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}
