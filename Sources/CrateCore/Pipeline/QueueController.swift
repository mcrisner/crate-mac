import Foundation
import Observation

@MainActor
@Observable
public final class QueueController {
    public private(set) var items: [QueueItem] = []
    public private(set) var batches: [Batch] = []
    /// Album/playlist tracks cleared from view. Their playlist still needs them.
    private var cleared: [UUID: QueueItem] = [:]
    /// Called once per album/playlist when every track has finished.
    public var onBatchFinished: ((Batch) -> Void)?
    public let xml = RekordboxXML()
    public private(set) var history: [HistoryEntry] = []
    public private(set) var dependencies: [DependencyStatus] = []
    public private(set) var libraryCount = 0
    public private(set) var indexStatus = "Not indexed yet"
    public private(set) var ready = false
    /// Set when Spotify asks Crate to back off for a long time.
    public internal(set) var queuePausedUntil: Date?
    public internal(set) var queueNotice: String?
    public internal(set) var updatingEngines = false
    public internal(set) var engineLog: [String] = []
    var fingerprintTask: Task<Void, Never>?
    private var backoff = Backoff()
    /// Tests point this at a temp file.
    var attentionURL = QueueController.defaultAttentionURL
    private var resumeTask: Task<Void, Never>?
    public var installLog: [String] = []
    public private(set) var installing: DependencyID?
    public var lastNotice: String?
    /// Set by the menu; the window asks before clearing.
    public var askClearHistory = false

    public let index: LibraryIndex
    public let upgrades: UpgradeScanner
    private var watcher: FolderWatcher?

    public init() {
        index = LibraryIndex(folder: AppSettings.libraryFolder)
        upgrades = UpgradeScanner(index: index)
        history = (try? JSONDecoder().decode([HistoryEntry].self, from: Data(contentsOf: Paths.history))) ?? []
        upgrades.onReplaced = { [weak self] old, new in try await self?.libraryFileMoved(from: old, to: new) }
    }

    /// Tests only: shows a batch without downloading anything.
    func load(_ batch: Batch, _ members: [QueueItem]) {
        for m in members { m.batchID = batch.id }
        batches.append(batch)
        items += members
    }

    // MARK: Setup

    public var missingRequired: [DependencyStatus] { dependencies.filter { !$0.found && $0.id.required } }

    public func bootstrap() async {
        AppSettings.pinLegacyLibraryIfNeeded()
        Paths.ensureDirectories()
        try? FileManager.default.createDirectory(at: AppSettings.libraryFolder, withIntermediateDirectories: true)
        try? TagScript.install()
        loadAttention()
        await refreshDependencies()
        if missingRequired.isEmpty { await startLibrary() }
    }

    public func refreshDependencies() async {
        dependencies = await Dependencies.check()
    }

    public func install(_ id: DependencyID) async {
        installing = id
        installLog = []
        do {
            try await Dependencies.install(id) { line in Task { @MainActor in self.appendInstall(line) } }
            appendInstall("Done.")
        } catch {
            appendInstall("Failed: \(error.localizedDescription)")
        }
        installing = nil
        await refreshDependencies()
        if missingRequired.isEmpty && !ready { await startLibrary() }
    }

    private func appendInstall(_ line: String) {
        installLog.append(line)
        if installLog.count > 500 { installLog.removeFirst(installLog.count - 500) }
    }

    public func startLibrary() async {
        do { try await index.open() } catch { indexStatus = error.localizedDescription; return }
        await index.setFolder(AppSettings.libraryFolder)
        indexStatus = "Indexing library…"
        await index.scan { msg in Task { @MainActor in self.indexStatus = msg } }
        libraryCount = await index.count
        indexStatus = Self.trackCount(libraryCount)
        ready = true
        startFingerprinting()
        let w = FolderWatcher { [weak self] in
            Task { @MainActor in await self?.rescan() }
        }
        w.start(AppSettings.libraryFolder)
        watcher = w
        pump()
        upgrades.resumeIfInterrupted()
    }

    public func rescan() async {
        await index.scan()
        libraryCount = await index.count
        indexStatus = Self.trackCount(libraryCount)
        startFingerprinting()
    }

    static func trackCount(_ n: Int) -> String { n == 1 ? "1 track" : "\(n) tracks" }

    public func libraryFolderChanged() async {
        await index.setFolder(AppSettings.libraryFolder)
        watcher?.start(AppSettings.libraryFolder)
        await rescan()
    }

    // MARK: Queue

    /// Queues every supported link in the text. Returns how many were added.
    @discardableResult
    public func add(text: String) -> Int { add(links: LinkDetector.detect(in: text)) }

    /// Queues links, with optional quick previews (title/art) to show until
    /// the full metadata is resolved.
    @discardableResult
    public func add(links: [DetectedLink], previews: [DetectedLink: LinkPreview] = [:]) -> Int {
        var added = 0
        for link in links {
            // Don't queue the same link twice while it is still pending.
            if items.contains(where: { $0.link.canonical == link.canonical && !$0.stage.isTerminal && $0.stage != .needsAttention }) { continue }
            // A single track already waiting in Needs attention: retry that one.
            if let waiting = items.first(where: { $0.link.canonical == link.canonical && $0.stage == .needsAttention && $0.batchID == nil && $0.task == nil }) {
                retry(waiting, clearOverride: true)
                added += 1
                continue
            }
            let item = QueueItem(link: link)
            item.preview = previews[link]
            items.insert(item, at: 0)
            added += 1
        }
        if added == 0 { lastNotice = links.isEmpty ? "No supported links found." : "Those links are already in the queue." }
        pump()
        return added
    }

    public var activeItems: [QueueItem] { items.filter { $0.stage != .needsAttention } }
    public var attentionItems: [QueueItem] { items.filter { $0.stage == .needsAttention } }

    private var runningCount: Int { items.filter { $0.task != nil }.count }

    func pump() {
        guard ready else { return }
        if let until = queuePausedUntil {
            if until > Date() { return }
            queuePausedUntil = nil
            queueNotice = nil
        }
        let limit = backoff.allowed(AppSettings.concurrency)
        for item in items.reversed() where runningCount < limit {
            guard item.stage == .queued, item.task == nil, !item.paused else { continue }
            item.task = Task { [weak self] in
                await self?.process(item)
                item.task = nil
                item.handle = nil
                if item.stage == .ready { self?.noteSuccess() }
                await self?.checkBatch(of: item)
                self?.pump()
            }
        }
    }

    public func pause(_ item: QueueItem) {
        item.paused = true
        item.handle?.pause()
        item.append("Paused")
    }

    public func resume(_ item: QueueItem) {
        item.paused = false
        item.handle?.resume()
        item.append("Resumed")
        pump()
    }

    public func cancel(_ item: QueueItem) {
        item.task?.cancel()
        item.handle?.cancel()
        if !item.stage.isTerminal { item.stage = .cancelled }
        item.append("Cancelled")
        if let m = item.metadata { Downloaders.forget(m) }
        cleanupStaging(item)
    }

    public func retry(_ item: QueueItem, clearOverride: Bool = false) {
        guard item.task == nil else { return }
        if clearOverride { item.overrideURL = nil }
        item.stage = .queued
        item.message = nil
        item.flags = []
        item.keptDespiteCheck = false
        item.decision = nil
        item.candidates = nil
        item.paused = false
        item.append("Retrying")
        pump()
        saveAttention()
    }

    public func remove(_ item: QueueItem) {
        if item.task != nil { cancel(item) }
        hide([item])
        saveAttention()
        if item.task == nil {
            if !item.stage.isTerminal { item.stage = .cancelled }
            Task { await checkBatch(of: item) }
        }
    }

    /// Finished rows that Clear Completed would remove.
    public var completedItems: [QueueItem] { items.filter { $0.stage.isTerminal && $0.task == nil } }

    public func clearFinished() { hide(completedItems) }

    /// Takes rows off screen. Album/playlist tracks stay known to their
    /// batch, so its rekordbox playlist and totals don't change.
    private func hide(_ gone: [QueueItem]) {
        let ids = Set(gone.map(\.id))
        for i in gone where i.batchID != nil { cleared[i.id] = i }
        items.removeAll { ids.contains($0.id) }
        // A batch with nothing left to finish is done; forget it.
        for b in batches where visibleItems(in: b).isEmpty
            && items(in: b).allSatisfy({ $0.stage.isTerminal && $0.task == nil }) && b.summary != nil {
            b.itemIDs.forEach { cleared[$0] = nil }
            batches.removeAll { $0.id == b.id }
        }
    }

    /// A library file was replaced: update everything that points at it.
    func libraryFileMoved(from old: String, to new: String) async throws {
        for i in items + Array(cleared.values) {
            if i.finalPath?.path == old { i.finalPath = URL(fileURLWithPath: new) }
            if let e = i.existingFile, e.path == old { i.existingFile = e.moved(to: new) }
        }
        if history.contains(where: { $0.path == old }) {
            for k in history.indices where history[k].path == old { history[k].path = new }
            if let d = try? JSONEncoder().encode(history) { try? d.write(to: Paths.history, options: .atomic) }
        }
        try await xml.remap([old: new])
    }

    // MARK: Decisions

    public func downloadAnyway(_ item: QueueItem) {
        item.decision = nil
        item.skipDedupe = true
        item.append("You chose: download anyway")
        retry(item)
    }

    public func skipAsDuplicate(_ item: QueueItem) {
        item.decision = nil
        item.stage = .alreadyInLibrary
        item.append("You chose: skip, already in library")
        record(item)
        Task { await checkBatch(of: item) }
    }

    public func keepStaged(_ item: QueueItem) {
        guard case .verification(let issue, let staged)? = item.decision, let meta = item.metadata else { return }
        item.keptDespiteCheck = true
        if item.flags.isEmpty { item.flags.append(issue) }
        item.decision = nil
        item.append("You chose: keep anyway")
        Task { await finish(item, file: staged, meta: meta); await checkBatch(of: item) }
    }

    /// "Better version available": keep the existing file untouched.
    public func keepExisting(_ item: QueueItem) {
        item.decision = nil
        item.stage = .alreadyInLibrary
        item.message = "Kept your existing copy"
        item.append("You chose: keep existing file")
        if let m = item.metadata { Downloaders.forget(m) }
        cleanupStaging(item)
        record(item)
        Task { await checkBatch(of: item) }
    }

    /// "Better version available": add the new file next to the old one.
    /// The old file is never replaced; swapping it in rekordbox is up to you.
    public func addBetterCopy(_ item: QueueItem) {
        guard case .betterVersion(_, let staged, _)? = item.decision, let meta = item.metadata else { return }
        item.decision = nil
        item.append("You chose: add the better copy alongside the existing file")
        Task { await finish(item, file: staged, meta: meta); await checkBatch(of: item) }
    }

    public func discardStaged(_ item: QueueItem) {
        item.decision = nil
        item.append("You chose: discard")
        if let m = item.metadata { Downloaders.forget(m) }
        cleanupStaging(item)
        fail(item, "Discarded after verification", step: 1)
        Task { await checkBatch(of: item) }
    }

    // MARK: Pipeline

    private func stagingDir(_ item: QueueItem) -> URL {
        Paths.staging.appendingPathComponent(item.id.uuidString, isDirectory: true)
    }

    func cleanupStaging(_ item: QueueItem) {
        try? FileManager.default.removeItem(at: stagingDir(item))
    }

    private func logger(_ item: QueueItem) -> @Sendable (String) -> Void {
        { line in Task { @MainActor in item.append(line) } }
    }

    func fail(_ item: QueueItem, _ message: String, step: Int) {
        item.stage = .needsAttention
        item.message = message
        item.failureStep = max(item.failureStep ?? 0, step)
        item.progress = nil
        item.append("Needs attention: \(message)")
        saveAttention()
    }

    private func process(_ item: QueueItem) async {
        let log = logger(item)
        let handle = ProcessHandle()
        item.handle = handle
        do {
            // 1. Resolve metadata. No audio is touched yet.
            item.stage = .resolving
            let resolved: [TrackMetadata]
            if let pre = item.metadata, pre.source == .spotify, pre.spotdlJSON == nil, item.link.source == .spotify, item.link.kind == .track {
                // Picked in Search: read Spotify's full details, as for a pasted link.
                item.append("Reading full details for \(pre.sourceURL)")
                resolved = try await SpotifyResolver.resolve(item.link, handle: handle, log: log).map { var m = $0; m.listName = pre.listName ?? m.listName; return m }
            } else if let pre = item.metadata {
                resolved = [pre]
            } else {
            item.append("Resolving \(item.link.url.absoluteString)")
            switch item.link.source {
            case .spotify:
                let resolveLog: @Sendable (String) -> Void = { line in
                    log(line)
                    // "Found 128 songs in my neck hurts (Playlist)" → show it while spotDL reads each song.
                    if let r = line.range(of: #"Found (\d+) songs in (.+?) \("#, options: .regularExpression) {
                        let text = String(line[r]).replacingOccurrences(of: " (", with: "")
                        Task { @MainActor in item.message = "\(text). Reading track details…" }
                    }
                }
                resolved = try await SpotifyResolver.resolve(item.link, handle: handle, log: resolveLog) { done, total in
                    Task { @MainActor in
                        item.progress = Double(done) / Double(max(total, 1))
                        item.message = "Reading track details: \(done) of \(total)"
                    }
                }
                item.progress = nil
            case .soundcloud:
                if item.link.kind == .set { item.message = "Reading the set…" }
                resolved = try await SoundCloudResolver.resolve(item.link, handle: handle, log: log) { item.append($0) }
            case .appleMusic: resolved = try await AppleMusicResolver.resolve(item.link, log: log)
            default:
                fail(item, "\(item.link.source.label) links arrive in a later phase.", step: 1); return
            }
            }
            if item.batchID == nil && (item.link.kind.isCollection || resolved.count > 1) {
                expand(item, into: resolved)
                return
            }
            guard let meta = resolved.first else { fail(item, "No tracks found", step: 1); return }
            item.metadata = meta
            item.append("Resolved: \(meta.displayArtist) – \(meta.taggedTitle) [ISRC \(meta.isrc ?? "none"), \(meta.duration.map { String(format: "%.0f s", $0) } ?? "?")]")
            try Task.checkCancellation()

            // 2. Check the library and this batch.
            item.stage = .checkingLibrary
            if !item.skipDedupe {
                if let dup = batchDuplicate(of: item, meta: meta) {
                    item.stage = .alreadyInLibrary
                    item.sameAs = dup.id
                    item.message = "Same track is earlier in this batch"
                    item.append(item.message!)
                    record(item)
                    return
                }
                switch await index.check(meta, tolerance: AppSettings.durationTolerance) {
                case .unique:
                    item.append("Not in library")
                case .duplicate(let f, let reason):
                    item.existingFile = f
                    item.stage = .alreadyInLibrary
                    item.message = reason
                    item.append("Already in library (\(reason)): \(f.path)")
                    record(item)
                    return
                case .ambiguous(let files, let reason):
                    item.existingFile = files.first
                    item.decision = .differentLength(existing: files)
                    item.stage = .needsDecision
                    item.message = reason
                    item.append("\(reason). Waiting for your choice.")
                    return
                }
            }
            try Task.checkCancellation()

            // 3. Download into staging.
            item.stage = .downloading
            item.progress = 0
            let dir = stagingDir(item)
            try? FileManager.default.removeItem(at: dir)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let progress: @Sendable (Double) -> Void = { p in Task { @MainActor in item.progress = p } }
            let result: DownloadResult
            var scoutLabel: String?
            if let override = item.overrideURL {
                item.append("Downloading the chosen source: \(override)")
                result = try await Recovery.downloadURL(override, into: dir, handle: handle, progress: progress, log: log)
            } else if AppSettings.preferBestQuality, meta.source == .spotify || meta.source == .appleMusic,
                      let (r, label) = try await betterSource(for: meta, dir: dir, handle: handle, progress: progress, log: log) {
                result = r
                scoutLabel = label
            } else {
                try? FileManager.default.removeItem(at: dir)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                result = try await acquire(item, meta: meta, dir: dir, handle: handle, progress: progress, log: log)
            }
            item.progress = nil
            if let m = result.matchedURL { item.append("Audio source: \(m)") }
            item.downloadedFrom = scoutLabel ?? Self.origin(of: result.matchedURL ?? meta.sourceURL)
            try Task.checkCancellation()

            // 4. Probe; Opus/Vorbis become AIFF (or M4A) because rekordbox can't play them.
            var file = result.file
            var probe = try await Probe.probe(file)
            item.append("Downloaded \(file.lastPathComponent): \(probe.badge), \(String(format: "%.1f s", probe.duration))")
            var transcoded = false
            if ["opus", "vorbis"].contains(probe.codec) {
                let fmt = AppSettings.opusFallback
                item.append("Source is \(probe.codec); converting to \(fmt.rawValue.uppercased()) for rekordbox")
                file = try await Transcode.fromOpus(file, to: fmt, handle: handle, log: log)
                let lossyRate = probe.bitrate
                probe = try await Probe.probe(file)
                if fmt == .m4a { probe.bitrate = probe.bitrate ?? lossyRate }
                probe.transcodedFromOpus = true
                transcoded = true
            }
            item.probe = probe

            // 5. Tag + artwork.
            item.stage = .tagging
            let (art, artNote) = await Artwork.fetch(for: meta, into: dir)
            if let artNote { item.append(artNote); if art == nil { item.flags.append("No artwork") } }
            var comment = meta.sourceURL
            if let match = meta.matchURL { comment += " | matched via \(match)" }
            if transcoded { comment += " | Transcoded from \(probe.codec == "pcm_s16be" ? "Opus to AIFF" : "Opus to M4A") by Crate" }
            let readBack = try await Tagger.write(meta, comment: comment, artwork: art, to: file)
            item.append("Tagged: \(readBack.artist ?? "?") – \(readBack.title ?? "?")")

            // 6. Verify before anything reaches the library.
            item.stage = .verifying
            let issues = verify(meta: meta, probe: probe, tags: readBack, comment: comment, item: item)
            if let blocking = issues.blocking {
                item.decision = .verification(issue: blocking, staged: file)
                item.stage = .needsDecision
                item.message = blocking
                item.append("Held in staging: \(blocking)")
                return
            }
            // 7. Same audio already in the library under other metadata?
            if !item.skipDedupe, Paths.tool("fpcalc") != nil {
                let fp = (try? await Fingerprint.compute(file)) ?? []
                item.fingerprint = fp
                if !fp.isEmpty, let (match, sim) = await index.fingerprintMatch(fp, duration: probe.duration) {
                    item.existingFile = match
                    item.append(String(format: "Same audio as %@ (%.0f%% similar)", URL(fileURLWithPath: match.path).lastPathComponent, sim * 100))
                    if isClearlyBetter(probe, than: match) {
                        item.decision = .betterVersion(existing: match, staged: file, newBadge: probe.badge)
                        item.stage = .needsDecision
                        item.message = "Better version available: \(probe.badge) vs your \(Self.badge(for: match))"
                        item.append(item.message!)
                        return
                    }
                    item.stage = .alreadyInLibrary
                    item.message = "Same audio as a file you have"
                    if let m = item.metadata { Downloaders.forget(m) }
                    cleanupStaging(item)
                    record(item)
                    return
                }
            }
            await finish(item, file: file, meta: meta)
        } catch is CancellationError {
            item.stage = .cancelled
            item.progress = nil
            if let m = item.metadata { Downloaders.forget(m) }
            cleanupStaging(item)
        } catch {
            if item.stage == .cancelled || handle.isCancelled || Task.isCancelled {
                item.stage = .cancelled
                item.progress = nil
                cleanupStaging(item)
            } else if let limit = RateLimit.from(error) {
                cleanupStaging(item)
                waitAndRetry(item, limit)
            } else if let e = error as? ResolveError {
                fail(item, e.localizedDescription, step: max(item.failureStep ?? 1, 1))
                cleanupStaging(item)
            } else {
                if let m = item.metadata { Downloaders.forget(m) }
                cleanupStaging(item)
                await recover(item, from: error)
            }
        }
    }

    /// The artist's SoundCloud, if it's better. A rate limit there waits
    /// instead of settling for lower quality; any other problem falls back.
    private func betterSource(for meta: TrackMetadata, dir: URL, handle: ProcessHandle,
                              progress: @escaping @Sendable (Double) -> Void, log: @escaping @Sendable (String) -> Void) async throws -> (DownloadResult, String)? {
        // A search that fails for another reason (several downloads searching
        // at once, a hiccup) gets one more try, so a track never misses a
        // better upload that a later Upgrades scan would find.
        for attempt in 1...2 {
            do {
                guard let pick = try await QualityScout.search(for: meta, handle: handle, log: log) else { return nil }
                let r = try await QualityScout.download(pick, into: dir, handle: handle, progress: progress, log: log)
                return (r, pick.label)
            } catch {
                if error is CancellationError { throw error }
                if let limit = RateLimit.from(error) { throw limit }
                log("Quality check didn't work (\(error.localizedDescription))\(attempt == 1 ? "; trying again" : "; using the usual source")")
                try? FileManager.default.removeItem(at: dir)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                if attempt == 1 { try await Task.sleep(for: .seconds(2)) }
            }
        }
        return nil
    }

    /// "YouTube Music", "SoundCloud"… from the URL the audio came from.
    static func origin(of url: String?) -> String? {
        guard let host = url.flatMap({ URL(string: $0)?.host?.lowercased() }) else { return nil }
        if host.contains("music.youtube") { return "YouTube Music" }
        if host.contains("youtube") || host.contains("youtu.be") { return "YouTube" }
        if host.contains("soundcloud") { return "SoundCloud" }
        if host.contains("bandcamp") { return "Bandcamp" }
        if host.contains("spotify") || host.contains("apple") { return "YouTube Music" }
        return host.replacingOccurrences(of: "www.", with: "")
    }

    private struct VerifyResult { var blocking: String? }

    private func verify(meta: TrackMetadata, probe: AudioProbe, tags: TagRecord, comment: String, item: QueueItem) -> VerifyResult {
        var r = VerifyResult()
        if !probe.isLossless, let k = probe.kbps, k < 120 {
            item.flags.append("Low bitrate (\(k) kbps)")
        }
        if let expected = meta.duration, expected > 45, probe.duration > 0, probe.duration < 35 {
            r.blocking = "Looks like a \(Int(probe.duration))-second preview clip (track is \(Int(expected)) s)"
        } else if let expected = meta.duration, abs(probe.duration - expected) > AppSettings.durationTolerance {
            let diff = probe.duration - expected
            item.flags.append(String(format: "Length off by %+.0f s", diff))
            if item.overrideURL != nil {
                // You picked this source yourself: keep it, flagged, no extra click.
                item.keptDespiteCheck = true
            } else {
                r.blocking = String(format: "Downloaded audio is %.0f s; the source says %.0f s. It may be the wrong match.", probe.duration, expected)
            }
        }
        if probe.duration <= 0 { r.blocking = "File has no playable audio" }
        if tags.title != meta.taggedTitle || tags.artist != meta.displayArtist { r.blocking = r.blocking ?? "Tag read-back does not match (title/artist)" }
        if (tags.comment ?? "") != comment { r.blocking = r.blocking ?? "Comment tag did not save" }
        if let isrc = meta.isrc, tags.isrc?.uppercased() != isrc { r.blocking = r.blocking ?? "ISRC tag did not save" }
        return r
    }

    private func finish(_ item: QueueItem, file: URL, meta: TrackMetadata) async {
        do {
            let dst = try LibraryMover.moveIntoLibrary(file, meta: meta, library: AppSettings.libraryFolder)
            item.finalPath = dst
            item.append("Moved into library: \(dst.lastPathComponent)")
            try? await Tagger.read([dst.path]) { rec in await self.index.add(rec) }
            if let fp = item.fingerprint, !fp.isEmpty { await index.setFingerprint(dst.path, fp) }
            libraryCount = await index.count
            item.stage = .ready
            item.message = nil
            record(item)
        } catch {
            fail(item, error.localizedDescription, step: 1)
        }
        cleanupStaging(item)
    }

    /// The same track earlier in the queue, still in flight or just finished.
    private func batchDuplicate(of item: QueueItem, meta: TrackMetadata) -> QueueItem? {
        let trust = meta.source == .spotify || meta.source == .appleMusic
        let keys = Normalizer.keys(title: meta.title, artists: meta.artists, trustArtists: trust)
        return items.first { other in
            guard other.id != item.id, let m = other.metadata, isEarlier(other, than: item),
                  [.checkingLibrary, .downloading, .tagging, .verifying, .ready].contains(other.stage) else { return false }
            if let a = m.isrc, a == meta.isrc { return true }
            if m.sourceURL == meta.sourceURL { return true }
            let otherKeys = Normalizer.keys(title: m.title, artists: m.artists, trustArtists: m.source == .spotify)
            let sameName = keys.contains { k in otherKeys.contains { k.matches($0) } }
            if sameName, let d1 = m.duration, let d2 = meta.duration { return abs(d1 - d2) <= AppSettings.durationTolerance }
            return false
        }
    }

    /// Empties the History list. Files and playlists aren't affected.
    public func clearHistory() {
        history = []
        if let data = try? JSONEncoder().encode(history) { try? data.write(to: Paths.history, options: .atomic) }
    }

    func record(_ item: QueueItem) {
        guard let m = item.metadata else { return }
        let e = HistoryEntry(id: item.id, date: Date(), title: m.taggedTitle, artist: m.displayArtist, source: m.source,
                             sourceURL: m.sourceURL, stage: item.stage, quality: item.probe?.badge,
                             path: item.finalPath?.path ?? item.existingFile?.path,
                             downloadedFrom: item.stage == .ready ? item.downloadedFrom : nil)
        history.removeAll { $0.id == e.id }
        // A track that finished no longer needs attention elsewhere in the list.
        if item.stage == .ready || item.stage == .alreadyInLibrary {
            items.removeAll { $0.id != item.id && $0.stage == .needsAttention && $0.task == nil && $0.metadata?.sourceURL == m.sourceURL && $0.batchID == nil }
            saveAttention()
        }
        history.insert(e, at: 0)
        if history.count > 5000 { history.removeLast(history.count - 5000) }
        if let data = try? JSONEncoder().encode(history) { try? data.write(to: Paths.history, options: .atomic) }
    }
}

// MARK: Albums and playlists

extension QueueController {
    /// Replaces a collection link's item with one item per track, in order.
    fileprivate func expand(_ parent: QueueItem, into tracks: [TrackMetadata]) {
        let title = tracks.first?.listName ?? tracks.first?.album ?? parent.link.url.lastPathComponent
        var children: [QueueItem] = []
        for (i, meta) in tracks.enumerated() {
            let child = QueueItem(link: parent.link)
            child.metadata = meta
            child.position = i
            child.append("From \(parent.link.kind.rawValue) \"\(title)\" (#\(i + 1) of \(tracks.count))")
            children.append(child)
        }
        let batch = Batch(link: parent.link, title: title, itemIDs: children.map(\.id))
        batch.notes = parent.log.filter { $0.contains("Warning:") || $0.contains("; skipped") }.map { $0.dropFirst(9).replacingOccurrences(of: "Warning: ", with: "") }
        for c in children { c.batchID = batch.id }
        batches.insert(batch, at: 0)
        let idx = items.firstIndex { $0.id == parent.id } ?? 0
        items.removeAll { $0.id == parent.id }
        items.insert(contentsOf: children, at: min(idx, items.count))
        parent.stage = .cancelled
        lastNotice = "Queued \(tracks.count) tracks from \"\(title)\""
    }

    func isEarlier(_ a: QueueItem, than b: QueueItem) -> Bool {
        if let ba = a.batchID, ba == b.batchID, let pa = a.position, let pb = b.position { return pa < pb }
        return a.addedAt < b.addedAt
    }

    /// Every track of the batch, including rows cleared from view.
    public func items(in batch: Batch) -> [QueueItem] {
        batch.itemIDs.compactMap { id in items.first { $0.id == id } ?? cleared[id] }
    }

    public func visibleItems(in batch: Batch) -> [QueueItem] {
        batch.itemIDs.compactMap { id in items.first { $0.id == id } }
    }

    /// When no track of a batch is still queued or running: write its
    /// rekordbox playlist (every track that has a file, in order, including
    /// ones that were already in the library) and report the totals.
    /// Runs again whenever a later decision changes the outcome.
    fileprivate func checkBatch(of item: QueueItem) async {
        guard let bid = item.batchID, let batch = batches.first(where: { $0.id == bid }) else { return }
        let members = items(in: batch)
        guard !members.contains(where: { $0.stage == .queued || $0.stage.isActive || $0.task != nil && $0.id != item.id }) else { return }

        var paths: [String] = []
        for m in members {
            if let p = path(for: m, members: members) { paths.append(p) }
        }
        let done = members.filter { $0.stage == .ready }.count
        let already = members.filter { $0.stage == .alreadyInLibrary }.count
        let attention = members.filter { $0.stage == .needsAttention || $0.stage == .needsDecision }.count
        var summary = "\(done)/\(members.count) done"
        if already > 0 { summary += ", \(already) already in library" }
        if attention > 0 { summary += ", \(attention) need\(attention == 1 ? "s" : "") attention" }
        if !paths.isEmpty {
            do {
                batch.playlistName = try await xml.upsert(id: batch.id, name: batch.title,
                    link: batch.link.canonical + (batch.isSelection ? "#selection" : ""), adding: batch.isSelection, paths: paths)
                batch.xmlWritten = true
                batch.summary = summary + " · added to rekordbox Inbox as \"\(batch.playlistName)\""
            } catch {
                batch.notes.append("Could not write rekordbox XML: \(error.localizedDescription)")
                batch.summary = summary
            }
        } else {
            batch.summary = summary
        }
        if !batch.notified {
            batch.notified = true
            onBatchFinished?(batch)
        }
    }

    /// The library file a batch member ended up pointing at.
    private func path(for m: QueueItem, members: [QueueItem]) -> String? {
        if let f = m.finalPath { return f.path }
        if let e = m.existingFile, m.stage == .alreadyInLibrary { return e.path }
        if let other = m.sameAs, let o = items.first(where: { $0.id == other }) ?? cleared[other] {
            return o.finalPath?.path ?? (o.stage == .alreadyInLibrary ? o.existingFile?.path : nil)
        }
        return nil
    }
}

// MARK: Fingerprints

extension QueueController {
    /// Fingerprints library files in the background, two at a time.
    func startFingerprinting() {
        guard fingerprintTask == nil, Paths.tool("fpcalc") != nil else { return }
        fingerprintTask = Task { [weak self] in
            guard let self else { return }
            let todo = await self.index.pathsMissingFingerprint()
            var done = 0
            await withTaskGroup(of: Void.self) { group in
                var it = todo.makeIterator()
                func next() -> Bool {
                    guard let path = it.next() else { return false }
                    group.addTask(priority: .background) {
                        let fp = (try? await Fingerprint.compute(URL(fileURLWithPath: path))) ?? []
                        await self.index.setFingerprint(path, fp)
                    }
                    return true
                }
                _ = next(); _ = next()
                while await group.next() != nil {
                    done += 1
                    _ = next()
                }
            }
            self.fingerprintTask = nil
        }
    }

    func isClearlyBetter(_ new: AudioProbe, than old: IndexedFile) -> Bool {
        let oldLossless = ["flac", "alac", "aiff", "wav"].contains(old.codec ?? "")
        if new.isLossless && !new.transcodedFromOpus && !oldLossless { return true }
        if oldLossless { return false }
        guard let n = new.kbps, let o = old.bitrate.map({ $0 / 1000 }), !new.isLossless else { return false }
        return n >= o + 96
    }

    static func badge(for f: IndexedFile) -> String {
        let codec = (f.codec ?? "?").uppercased()
        if ["FLAC", "ALAC", "AIFF", "WAV"].contains(codec) { return codec }
        return "\(codec) \(f.bitrate.map { String($0 / 1000) } ?? "?")"
    }
}

// MARK: Failure handling (steps 1–6)

extension QueueController {
    /// Steps 1 and 3a: retries with backoff on network errors and short
    /// Spotify 429s, then spotDL's other audio providers on a bad match.
    func acquire(_ item: QueueItem, meta: TrackMetadata, dir: URL, handle: ProcessHandle,
                 progress: @escaping @Sendable (Double) -> Void, log: @escaping @Sendable (String) -> Void) async throws -> DownloadResult {
        var networkTries = 0
        var providers: [String]? = nil
        while true {
            do {
                switch meta.source {
                case .spotify:
                    return try await Downloaders.spotdl(meta, providers: providers, into: dir, handle: handle, progress: progress, log: log)
                case .appleMusic:
                    // Apple's streams are never touched: spotDL finds the audio via
                    // the matched Spotify track (or a text search), and the file is
                    // tagged with Apple's metadata.
                    let query = meta.matchURL ?? "\(meta.displayArtist) - \(meta.title)"
                    item.append("Matching audio via spotDL: \(query)")
                    return try await Downloaders.spotdl(meta, query: query, providers: providers, into: dir, handle: handle, progress: progress, log: log)
                case .soundcloud:
                    return try await Downloaders.scdl(meta, into: dir, handle: handle, progress: progress, log: log)
                default:
                    throw DownloadError.engine("Unsupported source")
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if let limit = RateLimit.from(error) { throw limit }
                if let e = error as? ResolveError { throw e }
                let kind = FailureKind.classify(error.localizedDescription + "\n" + item.log.suffix(30).joined(separator: "\n"))
                Downloaders.forget(meta)
                try? FileManager.default.removeItem(at: dir)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                if kind == .network, networkTries < 3 {
                    networkTries += 1
                    let wait = 5.0 * pow(3.0, Double(networkTries - 1))
                    item.failureStep = max(item.failureStep ?? 0, 1)
                    item.append("Step 1: network error; retry \(networkTries) of 3 in \(Int(wait)) s")
                    try await Task.sleep(for: .seconds(wait))
                    continue
                }
                if kind == .noMatch, providers == nil, meta.source == .spotify || meta.source == .appleMusic {
                    providers = ["youtube", "soundcloud", "bandcamp", "piped"]
                    item.failureStep = max(item.failureStep ?? 0, 3)
                    item.append("Step 3: no good match on YouTube Music; trying spotDL's other providers (\(providers!.joined(separator: ", ")))")
                    continue
                }
                throw error
            }
        }
    }

    /// After automatic retries: engine errors point at "Update engines"
    /// (step 2); no match offers candidates (step 3) and song.link
    /// alternatives (step 4), plus a pasted link (step 5). Anything left goes
    /// to Needs attention (step 6). Nothing is dropped silently.
    func recover(_ item: QueueItem, from error: Error) async {
        let text = error.localizedDescription + "\n" + item.log.suffix(30).joined(separator: "\n")
        let kind = FailureKind.classify(text)
        item.append("Failure type: \(kind.rawValue)")
        switch kind {
        case .engine:
            fail(item, "Engine error. Click Update Engines, then Retry. (\(error.localizedDescription.split(separator: "\n").first ?? ""))", step: 2)
        case .network:
            fail(item, "Network error after 3 retries. Check your connection, then Retry.", step: 1)
        case .rateLimited:
            waitAndRetry(item, .rateLimited(retryAfter: RateLimit.retryAfter(text), output: text))
        case .noMatch, .other:
            guard item.metadata != nil else { fail(item, error.localizedDescription, step: 1); return }
            item.stage = .needsAttention
            item.progress = nil
            item.message = "Looking for other sources…"
            await findSources(item)
        }
        saveAttention()
    }

    /// Steps 3–4: YouTube and SoundCloud uploads (the artist's own first,
    /// then closest length) and song.link alternatives. The track stays where
    /// it is while this runs, so the screen you're on doesn't change.
    public func findSources(_ item: QueueItem) async {
        guard let meta = item.metadata, !item.searchingSources else { return }
        item.searchingSources = true
        defer { item.searchingSources = false }
        let attention = item.stage == .needsAttention
        if attention { item.failureStep = max(item.failureStep ?? 0, 3) }
        async let yt = Recovery.searchCandidates(for: meta, handle: nil)
        async let sc = Recovery.soundCloudCandidates(for: meta)
        async let alt = Recovery.odesli(for: meta, log: logger(item))
        let (ytResults, scResults, altResults) = await (yt, sc, alt)
        var seen = Set<String>()
        let found = (ytResults + scResults + altResults).filter { seen.insert($0.url).inserted && $0.url != item.overrideURL }
        item.append("Step 3–4: \(ytResults.count) YouTube, \(scResults.count) SoundCloud, \(altResults.count) song.link candidates")
        item.candidates = found
        if item.stage == .needsAttention {
            if found.isEmpty {
                fail(item, "No match found anywhere. Paste a link to use instead, or search Bandcamp or Beatport.", step: 6)
            } else {
                item.decision = .pickCandidate(found)
                item.message = "No good automatic match. Pick a source, or paste a link."
                item.failureStep = 5
            }
        } else if found.isEmpty {
            item.append("No other sources found")
        }
        saveAttention()
    }

    /// Needs attention: you've dealt with it yourself, so it leaves the list.
    public func resolve(_ item: QueueItem) {
        guard item.task == nil else { return }
        item.decision = nil
        item.candidates = nil
        item.stage = .cancelled
        item.message = "Marked resolved"
        item.append("You marked this resolved")
        cleanupStaging(item)
        if item.batchID == nil { hide([item]) }
        saveAttention()
        Task { await checkBatch(of: item) }
    }

    /// Download a picked candidate or a pasted URL, keeping the original
    /// link's metadata (steps 3 and 5).
    public func useSource(_ url: String, for item: QueueItem) {
        guard let parsed = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines)), parsed.scheme?.hasPrefix("http") == true else {
            item.message = "That isn't a link."
            return
        }
        if case .verification? = item.decision { cleanupStaging(item) }
        if case .betterVersion? = item.decision { cleanupStaging(item) }
        item.overrideURL = parsed.absoluteString
        item.decision = nil
        item.candidates = nil
        item.skipDedupe = true
        item.append("Using \(parsed.absoluteString) with the original metadata")
        retry(item)
    }

    /// Rate limit or bot check: the track goes back to waiting, the queue
    /// pauses, and fewer run at once when it continues. Never a failure.
    func waitAndRetry(_ item: QueueItem, _ limit: ResolveError) {
        var secs: Int?
        if case .rateLimited(let s, _) = limit { secs = s }
        if let m = item.metadata { Downloaders.forget(m) }
        item.stage = .queued
        item.progress = nil
        item.decision = nil
        item.message = "Rate limited. Crate will retry it."
        // Several tracks hit the same limit together; count that once.
        let alreadyPaused = (queuePausedUntil ?? .distantPast) > Date()
        if !alreadyPaused || secs != nil {
            let wait = alreadyPaused ? Double(secs ?? 0) : backoff.hit(retryAfter: secs, limit: AppSettings.concurrency)
            let until = Date().addingTimeInterval(wait)
            if until > (queuePausedUntil ?? .distantPast) { pauseQueue(until: until) }
        }
        item.append("Rate limited\(secs.map { " (asked to wait \($0) s)" } ?? ""); waiting, then \(backoff.allowed(AppSettings.concurrency)) at a time")
        saveAttention()
    }

    private func pauseQueue(until: Date) {
        queuePausedUntil = until
        let time = until.formatted(date: Calendar.current.isDateInToday(until) ? .omitted : .abbreviated, time: .shortened)
        queueNotice = "A music service asked Crate to slow down. Downloads continue at \(time)."
        resumeTask?.cancel()
        resumeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(1, until.timeIntervalSinceNow + 0.5)))
            if !Task.isCancelled { self?.pump() }
        }
    }

    private func noteSuccess() { backoff.ok(limit: AppSettings.concurrency) }

    public func resumeQueueNow() {
        resumeTask?.cancel()
        queuePausedUntil = nil
        queueNotice = nil
        pump()
    }

    /// Step 2: one click upgrades spotDL, scdl and yt-dlp in Crate's own environment.
    public func updateEngines() async {
        updatingEngines = true
        engineLog = []
        do {
            try await Recovery.updateEngines { line in Task { @MainActor in self.engineLog.append(line) } }
            await SearchHelper.spotify.stop()
            await SearchHelper.soundcloud.stop()
            await refreshDependencies()
            let detail = dependencies.first { $0.id == .engines }?.detail ?? ""
            engineLog.append("Updated: \(detail)")
            lastNotice = "Engines updated: \(detail)"
        } catch {
            engineLog.append("Update failed: \(error.localizedDescription)")
            lastNotice = "Engine update failed"
        }
        updatingEngines = false
    }

    // MARK: Needs attention persistence

    struct SavedAttention: Codable {
        var link: DetectedLink
        var metadata: TrackMetadata?
        var message: String?
        var failureStep: Int?
        var log: [String]
        var candidates: [Candidate]?
    }

    static let defaultAttentionURL = Paths.appSupport.appendingPathComponent("needs-attention.json")

    func saveAttention() {
        let saved = attentionItems.map { i -> SavedAttention in
            var c: [Candidate]?
            if case .pickCandidate(let list)? = i.decision { c = list }
            return SavedAttention(link: i.link, metadata: i.metadata, message: i.message, failureStep: i.failureStep, log: Array(i.log.suffix(200)), candidates: c)
        }
        if let d = try? JSONEncoder().encode(saved) { try? d.write(to: attentionURL, options: .atomic) }
    }

    func loadAttention() {
        guard let d = try? Data(contentsOf: attentionURL),
              let saved = try? JSONDecoder().decode([SavedAttention].self, from: d) else { return }
        for s in saved where !items.contains(where: { $0.link == s.link && $0.metadata?.sourceURL == s.metadata?.sourceURL }) {
            let item = QueueItem(link: s.link)
            item.metadata = s.metadata
            item.stage = .needsAttention
            item.message = s.message
            item.failureStep = s.failureStep
            item.log = s.log + ["(restored from last session)"]
            if let c = s.candidates, !c.isEmpty { item.decision = .pickCandidate(c); item.candidates = c }
            else if (s.failureStep ?? 0) >= 3, s.metadata != nil {
                Task { await self.findSources(item) }
            }
            items.append(item)
        }
    }
}

// MARK: Search

extension QueueController {
    /// Queues tracks picked in Search. They are already resolved, so they
    /// skip straight to the library check. Two or more tracks from one album
    /// become a batch, which also writes a rekordbox Inbox playlist.
    /// Download All on an album or set: tracks already in the library stay
    /// out of the queue, but still go in its rekordbox playlist.
    public func enqueueMissing(_ tracks: [TrackMetadata], collection: CollectionRef) async {
        var have: [String: IndexedFile] = [:]
        for t in tracks {
            if case .duplicate(let f, _) = await libraryStatus(t) { have[t.sourceURL] = f }
        }
        enqueue(tracks, collection: collection, total: tracks.count, inLibrary: have)
    }

    public func enqueue(_ tracks: [TrackMetadata], collection: CollectionRef? = nil, total: Int? = nil, inLibrary: [String: IndexedFile] = [:]) {
        guard !tracks.isEmpty else { return }
        var children: [QueueItem] = []
        for (i, meta) in tracks.enumerated() {
            guard let link = LinkDetector.parse(meta.sourceURL) else { continue }
            if items.contains(where: { $0.metadata?.sourceURL == meta.sourceURL && !$0.stage.isTerminal && $0.stage != .needsAttention }) { continue }
            let item = QueueItem(link: link)
            item.metadata = meta
            item.position = i
            if let f = inLibrary[meta.sourceURL] {
                item.stage = .alreadyInLibrary
                item.existingFile = f
                item.message = "Already in library"
            }
            item.append("Queued from Search")
            children.append(item)
        }
        guard !children.isEmpty else { lastNotice = "Already queued."; return }
        if let album = collection, children.count > 1 {
            let link = LinkDetector.parse(album.url.absoluteString)
                ?? DetectedLink(url: album.url, source: children[0].link.source, kind: .playlist, platformID: album.id)
            let some = tracks.count < (total ?? album.trackCount)
            let batch = Batch(link: link, title: some ? "\(album.title) (selection)" : album.title, itemIDs: children.map(\.id), isSelection: some)
            for c in children { c.batchID = batch.id }
            batches.insert(batch, at: 0)
        }
        let have = children.filter { $0.stage == .alreadyInLibrary }
        let get = children.filter { $0.stage != .alreadyInLibrary }
        // Already-owned tracks stay with their batch but out of sight.
        for c in have where c.batchID != nil { cleared[c.id] = c }
        items.insert(contentsOf: get, at: 0)
        if get.isEmpty {
            lastNotice = "All \(have.count) tracks are already in your library"
            if let c = have.first { Task { await checkBatch(of: c) } }
        } else {
            lastNotice = (get.count == 1 ? "Queued \(get[0].title)" : "Queued \(get.count) tracks") + (have.isEmpty ? "" : " · \(have.count) already in library")
        }
        pump()
    }

    /// "In library" only for a definite duplicate; a name match alone is just possible.
    public func libraryMatch(_ meta: TrackMetadata) async -> LibraryMatch {
        switch await libraryStatus(meta) {
        case .unique: .none
        case .duplicate: .inLibrary
        case .ambiguous: .possible
        }
    }

    /// Whether a search result is already in the library, without downloading.
    public func libraryStatus(_ meta: TrackMetadata) async -> DuplicateVerdict {
        guard ready else { return .unique }
        return await index.check(meta, tolerance: AppSettings.durationTolerance)
    }
}

public enum LibraryMatch: Sendable { case none, possible, inLibrary }
