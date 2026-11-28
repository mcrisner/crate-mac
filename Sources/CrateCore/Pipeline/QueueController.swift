import Foundation
import Observation

@MainActor
@Observable
public final class QueueController {
    public private(set) var items: [QueueItem] = []
    public private(set) var batches: [Batch] = []
    /// Called once per album/playlist when every track has finished.
    public var onBatchFinished: ((Batch) -> Void)?
    public let xml = RekordboxXML()
    public private(set) var history: [HistoryEntry] = []
    public private(set) var dependencies: [DependencyStatus] = []
    public private(set) var libraryCount = 0
    public private(set) var indexStatus = "Not indexed yet"
    public private(set) var ready = false
    public var installLog: [String] = []
    public private(set) var installing: DependencyID?
    public var lastNotice: String?

    public let index: LibraryIndex
    private var watcher: FolderWatcher?

    public init() {
        index = LibraryIndex(folder: AppSettings.libraryFolder)
        history = (try? JSONDecoder().decode([HistoryEntry].self, from: Data(contentsOf: Paths.history))) ?? []
    }

    // MARK: Setup

    public var missingRequired: [DependencyStatus] { dependencies.filter { !$0.found && $0.id.required } }

    public func bootstrap() async {
        Paths.ensureDirectories()
        try? TagScript.install()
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
        indexStatus = "\(libraryCount) tracks indexed"
        ready = true
        let w = FolderWatcher { [weak self] in
            Task { @MainActor in await self?.rescan() }
        }
        w.start(AppSettings.libraryFolder)
        watcher = w
        pump()
    }

    public func rescan() async {
        await index.scan()
        libraryCount = await index.count
        indexStatus = "\(libraryCount) tracks indexed"
    }

    public func libraryFolderChanged() async {
        await index.setFolder(AppSettings.libraryFolder)
        watcher?.start(AppSettings.libraryFolder)
        await rescan()
    }

    // MARK: Queue

    /// Queues every supported link in the text. Returns how many were added.
    @discardableResult
    public func add(text: String) -> Int {
        let links = LinkDetector.detect(in: text)
        var added = 0
        for link in links {
            // Don't queue the same link twice while it is still pending.
            if items.contains(where: { $0.link.canonical == link.canonical && !$0.stage.isTerminal && $0.stage != .needsAttention }) { continue }
            let item = QueueItem(link: link)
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

    private func pump() {
        guard ready else { return }
        let limit = AppSettings.concurrency
        for item in items.reversed() where runningCount < limit {
            guard item.stage == .queued, item.task == nil, !item.paused else { continue }
            item.task = Task { [weak self] in
                await self?.process(item)
                item.task = nil
                item.handle = nil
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

    public func retry(_ item: QueueItem) {
        guard item.task == nil else { return }
        item.stage = .queued
        item.message = nil
        item.flags = []
        item.decision = nil
        item.paused = false
        item.append("Retrying")
        pump()
    }

    public func remove(_ item: QueueItem) {
        if item.task != nil { cancel(item) }
        items.removeAll { $0.id == item.id }
    }

    public func clearFinished() {
        items.removeAll { $0.stage.isTerminal && $0.task == nil }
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
        guard case .verification(_, let staged)? = item.decision, let meta = item.metadata else { return }
        item.decision = nil
        item.append("You chose: keep anyway")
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

    private func cleanupStaging(_ item: QueueItem) {
        try? FileManager.default.removeItem(at: stagingDir(item))
    }

    private func logger(_ item: QueueItem) -> @Sendable (String) -> Void {
        { line in Task { @MainActor in item.append(line) } }
    }

    private func fail(_ item: QueueItem, _ message: String, step: Int) {
        item.stage = .needsAttention
        item.message = message
        item.failureStep = max(item.failureStep ?? 0, step)
        item.progress = nil
        item.append("Needs attention: \(message)")
    }

    private func process(_ item: QueueItem) async {
        let log = logger(item)
        let handle = ProcessHandle()
        item.handle = handle
        do {
            // 1. Resolve metadata. No audio is touched yet.
            item.stage = .resolving
            let resolved: [TrackMetadata]
            if let pre = item.metadata {
                resolved = [pre]
            } else {
            item.append("Resolving \(item.link.url.absoluteString)")
            switch item.link.source {
            case .spotify: resolved = try await SpotifyResolver.resolve(item.link, handle: handle, log: log)
            case .soundcloud: resolved = try await SoundCloudResolver.resolve(item.link, handle: handle, log: log)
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
            switch meta.source {
            case .spotify: result = try await Downloaders.spotdl(meta, into: dir, handle: handle, progress: progress, log: log)
            case .appleMusic:
                // Apple's streams are never touched: spotDL finds the audio via
                // the matched Spotify track (or a text search), and the file is
                // tagged with Apple's metadata below.
                let query = meta.matchURL ?? "\(meta.displayArtist) - \(meta.title)"
                item.append("Matching audio via spotDL: \(query)")
                result = try await Downloaders.spotdl(meta, query: query, into: dir, handle: handle, progress: progress, log: log)
            case .soundcloud: result = try await Downloaders.scdl(meta, into: dir, handle: handle, progress: progress, log: log)
            default: fail(item, "Unsupported source", step: 1); return
            }
            item.progress = nil
            if let m = result.matchedURL { item.append("Audio source: \(m)") }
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
            await finish(item, file: file, meta: meta)
        } catch is CancellationError {
            item.stage = .cancelled
            item.progress = nil
            if let m = item.metadata { Downloaders.forget(m) }
            cleanupStaging(item)
        } catch let e as ResolveError {
            if case .rateLimited(let secs, _) = e {
                fail(item, "Spotify is rate-limiting requests\(secs.map { " for \($0 / 60) min" } ?? ""). Try again later.", step: 1)
            } else {
                fail(item, e.localizedDescription, step: 1)
            }
            cleanupStaging(item)
        } catch {
            if let m = item.metadata { Downloaders.forget(m) }
            fail(item, error.localizedDescription, step: 1)
            cleanupStaging(item)
        }
    }

    private struct VerifyResult { var blocking: String? }

    private func verify(meta: TrackMetadata, probe: AudioProbe, tags: TagRecord, comment: String, item: QueueItem) -> VerifyResult {
        var r = VerifyResult()
        if !probe.isLossless, let k = probe.kbps, k < 128 {
            item.flags.append("Low bitrate (\(k) kbps)")
        }
        if let expected = meta.duration, expected > 45, probe.duration > 0, probe.duration < 35 {
            r.blocking = "Looks like a \(Int(probe.duration))-second preview clip (track is \(Int(expected)) s)"
        } else if let expected = meta.duration, abs(probe.duration - expected) > 3 {
            let diff = probe.duration - expected
            item.flags.append(String(format: "Length off by %+.0f s", diff))
            r.blocking = String(format: "Downloaded audio is %.0f s; the source says %.0f s. It may be the wrong match.", probe.duration, expected)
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

    private func record(_ item: QueueItem) {
        guard let m = item.metadata else { return }
        let e = HistoryEntry(id: item.id, date: Date(), title: m.taggedTitle, artist: m.displayArtist, source: m.source,
                             sourceURL: m.sourceURL, stage: item.stage, quality: item.probe?.badge,
                             path: item.finalPath?.path ?? item.existingFile?.path)
        history.removeAll { $0.id == e.id }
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
        batch.notes = parent.log.filter { $0.contains("Warning") || $0.contains("skipped") }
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

    public func items(in batch: Batch) -> [QueueItem] {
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
        batch.summary = summary

        if !paths.isEmpty {
            do {
                try await xml.upsert(id: batch.id, name: batch.playlistName, paths: paths)
                batch.xmlWritten = true
                batch.summary = summary + " · added to rekordbox Inbox as \"\(batch.playlistName)\""
            } catch {
                batch.notes.append("Could not write rekordbox XML: \(error.localizedDescription)")
            }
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
        if let other = m.sameAs, let o = items.first(where: { $0.id == other }) {
            return o.finalPath?.path ?? (o.stage == .alreadyInLibrary ? o.existingFile?.path : nil)
        }
        return nil
    }
}
