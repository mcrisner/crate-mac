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
    /// Extra warning after a replacement (playlist not updated).
    public var note: String?

    public init(path: String, title: String, artist: String, current: String, currentScore: Int, pick: QualityScout.Pick) {
        self.path = path; self.title = title; self.artist = artist
        self.current = current; self.currentScore = currentScore; self.pick = pick
    }
}

extension UpgradeCandidate {
    /// Skipped because it isn't the same audio; a plain Replace would only fail again.
    public var wasMismatch: Bool {
        status == .failed && (message?.hasPrefix("Lengths differ") == true || message?.hasPrefix("Audio doesn't match") == true)
    }

    /// File name of the replacement, if there is one.
    public var newFileName: String? {
        guard status == .replaced, let m = message, let r = m.range(of: "New file: ") else { return nil }
        return String(m[r.upperBound...])
    }

    public var newFileURL: URL? {
        newFileName.map { URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent($0) }
    }

    /// "A, B" instead of a tag's "A/B", only where the file name shows it's
    /// several artists (so AC/DC stays AC/DC). Tags are never changed.
    public var displayArtist: String {
        let commas = artist.replacingOccurrences(of: "/", with: ", ")
        return URL(fileURLWithPath: path).lastPathComponent.hasPrefix(commas) ? commas : artist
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
    public private(set) var memory = ScanMemory()
    /// Shown for a few seconds when a scan has nothing to do.
    public private(set) var notice: String?
    static let noticeTime: Double = 6
    private var noticeTask: Task<Void, Never>?
    private var starting = false
    /// Replace each upgrade as soon as the scan finds it (same checks as
    /// Replace). Remembered across launches.
    public var autoReplace: Bool {
        didSet { defaults.set(autoReplace, forKey: "upgradesAutoReplace") }
    }
    /// Told about every replaced file, so playlists can follow it.
    var onReplaced: ((String, String) async throws -> Void)?

    private let index: LibraryIndex
    private let defaults: UserDefaults
    private let stateURL: URL
    private let logURL: URL
    private var task: Task<Void, Never>?

    public nonisolated static let defaultStateURL = Paths.appSupport.appendingPathComponent("upgrades.json")

    struct State: Codable {
        var candidates: [UpgradeCandidate]
        var checked: [String: Double]?   // read from older versions only
        var memory: ScanMemory?
        var lastScan: Date?
    }

    /// Seconds between files; slower for a while after SoundCloud pushes back.
    private var pause: Double { AppSettings.scanPause * (backoff.hits == 0 ? 1 : Double(1 + backoff.hits * 2)) }
    private var backoff = Backoff()
    /// Shown while waiting out a rate limit.
    public private(set) var waitingUntil: Date?
    /// Files at or above this many kbps aren't worth checking.
    static let skipAbove = 256

    public init(index: LibraryIndex, stateURL: URL = UpgradeScanner.defaultStateURL, defaults: UserDefaults = .standard) {
        self.index = index
        self.stateURL = stateURL
        self.defaults = defaults
        self.logURL = stateURL.deletingPathExtension().appendingPathExtension("log")
        autoReplace = defaults.bool(forKey: "upgradesAutoReplace")
        if let d = try? Data(contentsOf: stateURL), let s = try? JSONDecoder().decode(State.self, from: d) {
            // A replace interrupted by quitting goes back to waiting.
            candidates = s.candidates.map { c in
                var c = c
                if c.status == .replacing { c.status = .found; c.message = nil }
                return c
            }
            memory = s.memory ?? ScanMemory(checked: s.checked ?? [:])
            lastScan = s.lastScan
        }
    }

    public var found: [UpgradeCandidate] { candidates.filter { $0.status != .ignored && $0.status != .replaced } }
    /// Rows Clear removes.
    public var clearable: [UpgradeCandidate] { candidates.filter { $0.status == .replaced || $0.status == .failed } }
    public var canResume: Bool { memory.interrupted }
    public var busy: Bool { scanning || starting || replacingAll || candidates.contains { $0.status == .replacing } }

    /// Removes finished rows. Waiting rows, ignored files and scan memory stay.
    public func clear() {
        candidates.removeAll { $0.status == .replaced || $0.status == .failed }
        replaceAllSummary = nil
        save()
    }

    public func start(rescanAll: Bool = false) {
        guard !scanning, !starting else { return }
        starting = true
        defaults.set(false, forKey: "upgradesStopped")
        setNotice(nil)
        task = Task { [weak self] in await self?.run(rescanAll: rescanAll) }
    }

    public func stop() {
        defaults.set(true, forKey: "upgradesStopped")
        task?.cancel()
    }

    /// A scan cut short by quitting (or an update relaunch) picks up where it
    /// left off at the next launch. One you stopped waits for you.
    public func resumeIfInterrupted() {
        guard canResume, !defaults.bool(forKey: "upgradesStopped") else { return }
        start()
    }

    private func setNotice(_ text: String?) {
        noticeTask?.cancel()
        notice = text
        guard text != nil else { return }
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.noticeTime))
            if !Task.isCancelled { self?.notice = nil }
        }
    }

    /// Runs `work`; on a rate limit or bot check, waits and tries the same
    /// file again, so it's never marked failed or scanned.
    func waitingOutLimits<T>(_ work: () async throws -> T) async throws -> T {
        while true {
            do {
                let r = try await work()
                backoff.ok(limit: 1)
                return r
            } catch {
                guard !(error is CancellationError), let limit = RateLimit.from(error) else { throw error }
                var secs: Int?
                if case .rateLimited(let s, _) = limit { secs = s }
                let wait = backoff.hit(retryAfter: secs, limit: 1) * waitScale
                waitingUntil = Date().addingTimeInterval(wait)
                defer { waitingUntil = nil }
                try await Task.sleep(for: .seconds(wait))
            }
        }
    }

    /// Tests only: shortens waits.
    var waitScale = 1.0

    static func mtime(_ path: String) -> Double? {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date)?.timeIntervalSince1970
    }

    private func run(rescanAll: Bool) async {
        defer { starting = false }
        // Every file counts; ones already good enough pass without a search.
        let all = await index.allFiles()
        let files = all.filter { f in
            let codec = (f.codec ?? "").lowercased()
            if ["flac", "alac", "aiff", "wav"].contains(codec) { return false }
            return (f.bitrate ?? 0) / 1000 < Self.skipAbove
        }
        memory.begin(rescan: rescanAll ? files.map(\.path) : nil)
        save()
        let ignored = Set(candidates.filter { $0.status == .ignored }.map(\.path))
        let todo = files.filter { f in
            guard let m = Self.mtime(f.path), !memory.isScanned(f.path, mtime: m) else { return false }
            // Ignored files are only looked at again by Rescan Everything.
            return memory.rescanLeft.contains(f.path) || !ignored.contains(f.path)
        }
        if todo.isEmpty {
            // Nothing to do: no progress flash, just say so.
            memory.finish()
            lastScan = Date()
            setNotice(all.isEmpty ? "No files to scan" : "All \(all.count) files already scanned")
            save()
            return
        }
        scanning = true
        var tags: [String: TagRecord] = [:]
        try? await Tagger.read(todo.map(\.path)) { tags[$0.path] = $0 }
        total = all.count
        scanned = all.count - todo.count
        for f in todo {
            if Task.isCancelled { break }
            // Read before searching, so a file edited meanwhile is scanned again.
            guard let mtime = Self.mtime(f.path) else { memory.searchFailed(f.path); scanned += 1; continue }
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
            do {
                let pick = try await waitingOutLimits {
                    try await QualityScout.search(for: meta, baseline: score, margin: margin, trustArtists: false, lengthWindow: 3, handle: nil, log: { _ in })
                }
                memory.mark(f.path, mtime: mtime)
                if let pick, !candidates.contains(where: { $0.path == f.path && $0.status == .replacing }) {
                    let c = UpgradeCandidate(path: f.path, title: title, artist: artists.joined(separator: ", "),
                                             current: "\((f.codec ?? "?").uppercased()) \(score)", currentScore: score, pick: pick)
                    candidates.removeAll { $0.path == f.path }
                    candidates.append(c)
                    save()
                    if autoReplace, !Task.isCancelled { await replace(c) }
                }
            } catch {
                // Only Stop Scan ends the scan. A search that failed for any
                // other reason is tried again next scan; the rest carry on.
                if Task.isCancelled { break }
                memory.searchFailed(f.path)
            }
            scanned += 1
            save()
            try? await Task.sleep(for: .seconds(pause))
        }
        if !Task.isCancelled { memory.finish() }
        scanning = false
        current = nil
        lastScan = Date()
        save()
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
                try? await Task.sleep(for: .seconds(self.pause))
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
        save()
    }

    /// Replaces one file you approved. With `anyway`, the length and
    /// fingerprint match is skipped (Redownload); everything else still
    /// applies. If anything fails, your file is left exactly as it was.
    public func replace(_ c: UpgradeCandidate, anyway: Bool = false, from link: String? = nil) async {
        guard let cur = candidates.first(where: { $0.path == c.path }), cur.status == .found || cur.status == .failed else { return }
        var c = c
        if let link { c.pick = QualityScout.Pick(url: link, format: "download/bestaudio[ext=m4a]", label: "pasted link", score: 0) }
        update(c.path) { $0.status = .replacing; $0.message = anyway ? "Downloading…" : "Downloading and checking…" }
        do {
            let pick = c.pick
            let dst = try await waitingOutLimits {
                try await FileReplacer().replace(old: URL(fileURLWithPath: c.path), title: c.title, artist: c.artist, pick: pick, matchAudio: !anyway)
            }
            update(c.path) { $0.status = .replaced; $0.pick = c.pick; $0.message = "Replaced. New file: \(dst.lastPathComponent)" }
            memory.replaced(c.path, with: dst.path, mtime: Self.mtime(dst.path) ?? 0)
            save()
            do { try await onReplaced?(c.path, dst.path) } catch {
                update(c.path) { $0.note = "rekordbox playlist not updated: \(error.localizedDescription)" }
            }
            log("\(anyway ? "Redownloaded" : "Replaced") \(URL(fileURLWithPath: c.path).lastPathComponent) (\(c.current)) with \(dst.lastPathComponent) (\(c.pick.label)) from \(c.pick.url); original in Trash")
        } catch {
            if Task.isCancelled || error is CancellationError {
                update(c.path) { $0.status = cur.status; $0.message = cur.message }
            } else {
                update(c.path) { $0.status = .failed; $0.message = error.localizedDescription }
            }
        }
        save()
    }

    /// Every replacement is appended to upgrades.log in Crate's folder.
    private func log(_ line: String) {
        let url = logURL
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
        let s = State(candidates: candidates, checked: nil, memory: memory, lastScan: lastScan)
        if let d = try? JSONEncoder().encode(s) { try? d.write(to: stateURL, options: .atomic) }
    }
}
