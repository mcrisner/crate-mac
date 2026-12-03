import Foundation
import Observation

public struct UpgradeCandidate: Codable, Identifiable, Hashable, Sendable {
    public enum Status: String, Codable, Sendable { case found, replacing, replaced, failed, ignored }
    public var id: String { path }
    public var path: String
    public var title: String
    public var artist: String
    public var current: String        // "MP3 128"
    public var currentScore: Int
    public var pick: QualityScout.Pick
    public var status: Status = .found
    public var message: String?

    public init(path: String, title: String, artist: String, current: String, currentScore: Int, pick: QualityScout.Pick) {
        self.path = path; self.title = title; self.artist = artist
        self.current = current; self.currentScore = currentScore; self.pick = pick
    }
}

/// Scans the library for files that have a clearly better source: the same
/// recording on the artist's SoundCloud at a higher quality. It only reports;
/// a file is replaced only when you approve that one file.
@MainActor
@Observable
public final class UpgradeScanner {
    public private(set) var candidates: [UpgradeCandidate] = []
    public private(set) var scanning = false
    public private(set) var scanned = 0
    public private(set) var total = 0
    public private(set) var current: String?
    public private(set) var lastScan: Date?
    /// Replace each upgrade as soon as the scan finds it (same checks as Replace).
    public var autoReplace: Bool {
        get { UserDefaults.standard.bool(forKey: "upgradesAutoReplace") }
        set { UserDefaults.standard.set(newValue, forKey: "upgradesAutoReplace") }
    }

    /// Told about every replaced file, so playlists can follow it.
    var onReplaced: ((String, String) async throws -> Void)?

    private let index: LibraryIndex
    private var task: Task<Void, Never>?
    /// path → mtime of files already checked, so a scan resumes where it left off.
    private var checked: [String: Double] = [:]

    static var stateURL: URL { Paths.appSupport.appendingPathComponent("upgrades.json") }

    struct State: Codable {
        var candidates: [UpgradeCandidate]
        var checked: [String: Double]
        var lastScan: Date?
    }

    /// Seconds between files, to stay well under SoundCloud's rate limits.
    static let pause: Double = 2.0
    /// Files at or above this many kbps aren't worth checking.
    static let skipAbove = 256

    public init(index: LibraryIndex) {
        self.index = index
        if let d = try? Data(contentsOf: Self.stateURL), let s = try? JSONDecoder().decode(State.self, from: d) {
            candidates = s.candidates
            checked = s.checked
            lastScan = s.lastScan
        }
    }

    public var found: [UpgradeCandidate] { candidates.filter { $0.status != .ignored && $0.status != .replaced } }

    public func start(rescanAll: Bool = false) {
        guard !scanning else { return }
        if rescanAll { checked = [:] }
        scanning = true
        task = Task { [weak self] in await self?.run() }
    }

    public func stop() {
        task?.cancel()
    }

    private func run() async {
        defer { scanning = false; current = nil; lastScan = Date(); save() }
        let files = await index.allFiles().filter { f in
            let codec = (f.codec ?? "").lowercased()
            if ["flac", "alac", "aiff", "wav"].contains(codec) { return false }
            return (f.bitrate ?? 0) / 1000 < Self.skipAbove
        }
        var tags: [String: TagRecord] = [:]
        try? await Tagger.read(files.map(\.path)) { tags[$0.path] = $0 }
        let todo = files.filter { f in
            guard let mtime = tags[f.path]?.mtime else { return true }
            return checked[f.path] != mtime
        }
        total = files.count
        scanned = files.count - todo.count
        for f in todo {
            if Task.isCancelled { break }
            let rec = tags[f.path]
            let fileName = URL(fileURLWithPath: f.path).deletingPathExtension().lastPathComponent
            let title = rec?.title ?? fileName
            let artists = (rec?.artist ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            current = "\(artists.first ?? "") – \(title)"
            let score = (f.bitrate ?? 0) / 1000
            var meta = TrackMetadata(title: title, artists: artists.isEmpty ? [fileName] : artists, sourceURL: "", source: .soundcloud)
            meta.duration = f.duration
            // Lossless always counts; lossy must be at least ~25% better.
            let margin = max(24, score / 4)
            if let pick = await QualityScout.findBetter(for: meta, baseline: score, margin: margin, trustArtists: false, handle: nil, log: { _ in }) {
                let codec = (f.codec ?? "?").uppercased()
                let c = UpgradeCandidate(path: f.path, title: title, artist: artists.joined(separator: ", "),
                                         current: "\(codec) \(score)", currentScore: score, pick: pick)
                candidates.removeAll { $0.path == f.path }
                candidates.append(c)
                if autoReplace { await replace(c) }
            }
            checked[f.path] = rec?.mtime ?? 0
            scanned += 1
            if scanned % 10 == 0 { save() }
            try? await Task.sleep(for: .seconds(Self.pause))
        }
    }

    public private(set) var replacingAll = false
    public private(set) var replaceAllProgress: (done: Int, total: Int) = (0, 0)
    public private(set) var replaceAllSummary: String?
    private var replaceAllTask: Task<Void, Never>?

    /// Replace All: the same checks as Replace, one file at a time with a
    /// pause between downloads. Files that fail a check are left untouched.
    public func replaceAll() {
        guard !replacingAll else { return }
        let todo = candidates.filter { $0.status == .found }
        guard !todo.isEmpty else { return }
        replacingAll = true
        replaceAllSummary = nil
        replaceAllProgress = (0, todo.count)
        replaceAllTask = Task { [weak self] in
            guard let self else { return }
            for c in todo {
                if Task.isCancelled { break }
                await self.replace(c)
                self.replaceAllProgress.done += 1
                try? await Task.sleep(for: .seconds(Self.pause))
            }
            let paths = Set(todo.map(\.path))
            let mine = self.candidates.filter { paths.contains($0.path) }
            let replaced = mine.filter { $0.status == .replaced }.count
            let failed = mine.filter { $0.status == .failed }.count
            let notRun = mine.filter { $0.status == .found }.count
            var s = "Replaced \(replaced) of \(todo.count)"
            if failed > 0 { s += " · \(failed) skipped (failed a check; your files are unchanged)" }
            if notRun > 0 { s += " · \(notRun) not run (stopped)" }
            self.replaceAllSummary = s
            self.replacingAll = false
        }
    }

    public func stopReplaceAll() { replaceAllTask?.cancel() }

    public func ignore(_ c: UpgradeCandidate) {
        update(c.path) { $0.status = .ignored }
    }

    /// Replaces one file you approved: downloads the better source to
    /// staging, checks it is the same recording (length within 3 s and the
    /// audio fingerprint matches your file), copies your file's tags and
    /// artwork onto it, moves your old file to the Trash, and puts the new
    /// file in the library under the same name. If anything fails, your file
    /// is left exactly as it was.
    public func replace(_ c: UpgradeCandidate) async {
        update(c.path) { $0.status = .replacing; $0.message = "Downloading and checking…" }
        do {
            let dst = try await Self.performReplace(c)
            let when = Date().formatted(date: .abbreviated, time: .shortened)
            update(c.path) { $0.status = .replaced; $0.message = "Replaced \(when). Old file is in the Trash. New file: \(dst.lastPathComponent)" }
            do { try await onReplaced?(c.path, dst.path) } catch {
                update(c.path) { $0.message = ($0.message ?? "") + ". rekordbox playlist not updated: \(error.localizedDescription)" }
            }
            log("Replaced \(URL(fileURLWithPath: c.path).lastPathComponent) (\(c.current)) with \(dst.lastPathComponent) (\(c.pick.label)) from \(c.pick.url); original in Trash")
        } catch {
            update(c.path) { $0.status = .failed; $0.message = error.localizedDescription }
        }
        save()
    }

    /// The replace itself: download to staging, check it's the same
    /// recording (length within 3 s, fingerprint match), copy tags and
    /// artwork, move the old file to the Trash, put the new one in its place.
    /// Throws before touching the old file if any check fails.
    public static func performReplace(_ c: UpgradeCandidate) async throws -> URL {
        let staging = Paths.staging.appendingPathComponent("upgrade-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        let old = URL(fileURLWithPath: c.path)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let result = try await QualityScout.download(c.pick, into: staging, handle: nil, progress: { _ in }, log: { _ in })
        let newProbe = try await Probe.probe(result.file)
        let oldProbe = try await Probe.probe(old)
        guard abs(newProbe.duration - oldProbe.duration) <= 3 else {
            throw ResolveError.notFound(String(format: "Lengths differ (%.0f s vs your %.0f s); not the same edit", newProbe.duration, oldProbe.duration))
        }
        if ["opus", "vorbis"].contains(newProbe.codec) { throw ResolveError.notFound("Upgrade came as Opus; skipped") }
        if Paths.tool("fpcalc") != nil {
            let a = try await Fingerprint.compute(result.file)
            let b = try await Fingerprint.compute(old)
            let sim = Fingerprint.similarity(a, b)
            guard sim >= 0.82 else { throw ResolveError.notFound(String(format: "Audio doesn't match your file (%.0f%% similar)", sim * 100)) }
        }
        var rec: TagRecord?
        try await Tagger.read([old.path]) { rec = $0 }
        var meta = TrackMetadata(title: rec?.title ?? c.title, artists: [rec?.artist ?? c.artist], sourceURL: c.pick.url, source: .soundcloud)
        meta.album = rec?.album
        meta.albumArtist = rec?.album_artist
        meta.genre = rec?.genre
        meta.date = rec?.date
        meta.isrc = rec?.isrc
        meta.trackNumber = rec?.track.flatMap { Int($0) }
        meta.discNumber = rec?.disc.flatMap { Int($0) }
        let art = staging.appendingPathComponent("cover.jpg")
        if let ffmpeg = Paths.tool("ffmpeg") {
            _ = try? await ProcessRunner.run(ffmpeg, ["-nostdin", "-loglevel", "error", "-y", "-i", old.path, "-an", "-frames:v", "1", art.path])
        }
        var comment = rec?.comment ?? ""
        comment += (comment.isEmpty ? "" : " | ") + "Upgraded to \(c.pick.label) from \(c.pick.url) by Crate"
        _ = try await Tagger.write(meta, comment: comment, artwork: FileManager.default.fileExists(atPath: art.path) ? art : nil, to: result.file)

        var trashed: NSURL?
        try FileManager.default.trashItem(at: old, resultingItemURL: &trashed)
        let dst = old.deletingPathExtension().appendingPathExtension(result.file.pathExtension.lowercased())
        do {
            guard !FileManager.default.fileExists(atPath: dst.path) else { throw CocoaError(.fileWriteFileExists) }
            try FileManager.default.moveItem(at: result.file, to: dst)
        } catch {
            if let t = trashed as URL? { try? FileManager.default.moveItem(at: t, to: old) }
            throw error
        }
        return dst
    }

    /// Every replacement is appended to upgrades.log in Crate's folder.
    private func log(_ line: String) {
        let url = Paths.appSupport.appendingPathComponent("upgrades.log")
        let entry = "\(ISO8601DateFormatter().string(from: Date())) \(line)\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(entry.utf8)); try? h.close()
        } else {
            try? entry.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func update(_ path: String, _ f: (inout UpgradeCandidate) -> Void) {
        guard let i = candidates.firstIndex(where: { $0.path == path }) else { return }
        f(&candidates[i])
    }

    private func save() {
        let s = State(candidates: candidates, checked: checked, lastScan: lastScan)
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: Self.stateURL, options: .atomic) }
    }
}
