import Foundation
import SQLite3

public struct IndexedFile: Sendable, Hashable, Identifiable {
    public var id: String { path }
    public let path: String
    public let title: String?
    public let artist: String?
    public let isrc: String?
    public let duration: Double?
    public let codec: String?
    public let bitrate: Int?
    public let fingerprint: String?

    func moved(to path: String) -> IndexedFile {
        IndexedFile(path: path, title: title, artist: artist, isrc: isrc, duration: duration, codec: codec, bitrate: bitrate, fingerprint: fingerprint)
    }
}

public enum DuplicateVerdict: Sendable {
    case unique
    /// Definitely the same track. `reason` is shown in the queue.
    case duplicate(IndexedFile, reason: String)
    /// Same name, different length: the user decides.
    case ambiguous([IndexedFile], reason: String)
}

/// Read-only index of the library folder. Crate never writes to the files it
/// indexes; it only reads tags and stats.
public actor LibraryIndex {
    private var db: OpaquePointer?
    public private(set) var folder: URL
    public private(set) var count = 0
    private var scanning = false
    private var rescanRequested = false

    public init(folder: URL) {
        self.folder = folder
    }

    public func open() throws {
        Paths.ensureDirectories()
        guard sqlite3_open(Paths.indexDB.path, &db) == SQLITE_OK else { throw ResolveError.engine("Could not open the library index") }
        exec("PRAGMA journal_mode=WAL")
        var stored = 0
        query("PRAGMA user_version") { stored = Int(sqlite3_column_int($0, 0)) }
        let wanted = 100 + Normalizer.version
        if stored != wanted {
            exec("DROP TABLE IF EXISTS files"); exec("DROP TABLE IF EXISTS urls"); exec("DROP TABLE IF EXISTS names")
            exec("PRAGMA user_version=\(wanted)")
        }
        exec("""
        CREATE TABLE IF NOT EXISTS files(
          path TEXT PRIMARY KEY, size INTEGER, mtime REAL, title TEXT, artist TEXT, album TEXT,
          isrc TEXT, duration REAL, codec TEXT, bitrate INTEGER, fingerprint TEXT)
        """)
        exec("CREATE TABLE IF NOT EXISTS urls(url TEXT, path TEXT)")
        exec("CREATE TABLE IF NOT EXISTS names(title_key TEXT, artists TEXT, path TEXT)")
        exec("CREATE INDEX IF NOT EXISTS urls_url ON urls(url)")
        exec("CREATE INDEX IF NOT EXISTS names_key ON names(title_key)")
        exec("CREATE INDEX IF NOT EXISTS files_isrc ON files(isrc)")
        refreshCount()
    }

    public func setFolder(_ url: URL) { folder = url }

    // MARK: Scanning

    /// Incremental scan: only files whose size or mtime changed are re-read.
    /// Calls during a scan coalesce into one follow-up scan.
    public func scan(log: (@Sendable (String) -> Void)? = nil) async {
        if scanning { rescanRequested = true; return }
        scanning = true
        defer { scanning = false }
        repeat {
            rescanRequested = false
            await scanOnce(log: log)
        } while rescanRequested
    }

    private func scanOnce(log: (@Sendable (String) -> Void)?) async {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        // Flat folder by design: no recursion.
        let items = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        var onDisk: [String: (Int64, Double)] = [:]
        for u in items where audioExtensions.contains(u.pathExtension.lowercased()) {
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            onDisk[u.path] = (Int64(v.fileSize ?? 0), v.contentModificationDate?.timeIntervalSince1970 ?? 0)
        }
        var known: [String: (Int64, Double)] = [:]
        query("SELECT path, size, mtime FROM files") { s in
            known[String(cString: sqlite3_column_text(s, 0))] = (sqlite3_column_int64(s, 1), sqlite3_column_double(s, 2))
        }
        let removed = known.keys.filter { onDisk[$0] == nil }
        for p in removed { delete(p) }
        let changed = onDisk.filter { p, st in
            guard let k = known[p] else { return true }
            return k.0 != st.0 || abs(k.1 - st.1) > 0.5
        }.map(\.key).sorted()
        if !changed.isEmpty { log?("Indexing \(changed.count) file(s)…") }
        for chunk in stride(from: 0, to: changed.count, by: 200).map({ Array(changed[$0..<min($0 + 200, changed.count)]) }) {
            var recs: [TagRecord] = []
            try? await Tagger.read(chunk) { recs.append($0) }
            exec("BEGIN")
            for r in recs { upsert(r) }
            exec("COMMIT")
        }
        refreshCount()
        if !changed.isEmpty || !removed.isEmpty { log?("Library index: \(count) files (\(changed.count) updated, \(removed.count) removed)") }
    }

    /// Adds a file Crate just moved into the library, without a full scan.
    public func add(_ rec: TagRecord) {
        upsert(rec)
        refreshCount()
    }

    private func upsert(_ r: TagRecord) {
        guard r.error == nil else { return }
        delete(r.path)
        run("INSERT INTO files(path,size,mtime,title,artist,album,isrc,duration,codec,bitrate,fingerprint) VALUES(?,?,?,?,?,?,?,?,?,?,NULL)",
            [r.path, r.size, r.mtime, r.title, r.artist, r.album, r.isrc?.uppercased(), r.duration, r.codec, r.bitrate])
        for u in Set((r.urls ?? []).compactMap { URL(string: $0) }.map(LinkDetector.canonical)) {
            run("INSERT INTO urls(url,path) VALUES(?,?)", [u, r.path])
        }
        let title = r.title ?? URL(fileURLWithPath: r.path).deletingPathExtension().lastPathComponent
        let artists = r.artist.map { [$0] } ?? []
        for k in Normalizer.keys(title: title, artists: artists, trustArtists: false) {
            run("INSERT INTO names(title_key,artists,path) VALUES(?,?,?)", [k.titleKey, k.artists.sorted().joined(separator: "|"), r.path])
        }
    }

    private func delete(_ path: String) {
        fpCache[path] = nil
        run("DELETE FROM files WHERE path=?", [path])
        run("DELETE FROM urls WHERE path=?", [path])
        run("DELETE FROM names WHERE path=?", [path])
    }

    private func refreshCount() {
        query("SELECT COUNT(*) FROM files") { count = Int(sqlite3_column_int($0, 0)) }
    }

    // MARK: Lookup

    public func file(at path: String) -> IndexedFile? {
        var f: IndexedFile?
        query("SELECT path,title,artist,isrc,duration,codec,bitrate,fingerprint FROM files WHERE path=?", [path]) { f = Self.row($0) }
        return f
    }

    /// Duplicate check against resolved metadata, before any download.
    public func check(_ meta: TrackMetadata, tolerance: Double) -> DuplicateVerdict {
        if let isrc = meta.isrc, !isrc.isEmpty {
            var hit: IndexedFile?
            query("SELECT path,title,artist,isrc,duration,codec,bitrate,fingerprint FROM files WHERE isrc=? LIMIT 1", [isrc.uppercased()]) { hit = Self.row($0) }
            if let hit { return .duplicate(hit, reason: "Same ISRC (\(isrc))") }
        }
        for raw in [meta.sourceURL, meta.matchURL].compactMap({ $0 }) {
            guard let u = URL(string: raw) else { continue }
            let canon = LinkDetector.canonical(u)
            var hit: IndexedFile?
            query("SELECT f.path,f.title,f.artist,f.isrc,f.duration,f.codec,f.bitrate,f.fingerprint FROM urls u JOIN files f ON f.path=u.path WHERE u.url=? LIMIT 1", [canon]) { hit = Self.row($0) }
            if let hit { return .duplicate(hit, reason: "Same source URL") }
        }
        let trust = meta.source == .spotify || meta.source == .appleMusic
        let mine = Normalizer.keys(title: meta.title, artists: meta.artists, trustArtists: trust)
        var candidates: [String: IndexedFile] = [:]
        for k in mine {
            query("SELECT n.artists,f.path,f.title,f.artist,f.isrc,f.duration,f.codec,f.bitrate,f.fingerprint FROM names n JOIN files f ON f.path=n.path WHERE n.title_key=?", [k.titleKey]) { s in
                let artists = Set(String(cString: sqlite3_column_text(s, 0)).split(separator: "|").map(String.init))
                guard !artists.isDisjoint(with: k.artists) else { return }
                let f = Self.row(s, offset: 1)
                candidates[f.path] = f
            }
        }
        guard !candidates.isEmpty else { return .unique }
        let sorted = candidates.values.sorted { $0.path < $1.path }
        if let d = meta.duration {
            if let close = sorted.first(where: { f in f.duration.map { abs($0 - d) <= tolerance } ?? false }) {
                return .duplicate(close, reason: "Same artist and title, same length")
            }
            return .ambiguous(sorted, reason: "Same artist and title, different length")
        }
        return .ambiguous(sorted, reason: "Same artist and title (source has no duration)")
    }

    public func allFiles() -> [IndexedFile] {
        var out: [IndexedFile] = []
        query("SELECT path,title,artist,isrc,duration,codec,bitrate,fingerprint FROM files ORDER BY path") { out.append(Self.row($0)) }
        return out
    }

    public func fingerprint(of path: String) -> [UInt32]? {
        if let c = fpCache[path] { return c }
        return file(at: path)?.fingerprint.map(Fingerprint.decode)
    }

    // MARK: Fingerprints

    private var fpCache: [String: [UInt32]] = [:]

    public func pathsMissingFingerprint() -> [String] {
        var out: [String] = []
        query("SELECT path FROM files WHERE fingerprint IS NULL ORDER BY path") { out.append(String(cString: sqlite3_column_text($0, 0))) }
        return out
    }

    public func setFingerprint(_ path: String, _ fp: [UInt32]) {
        // An empty marker means "tried, no fingerprint" so it isn't retried forever.
        run("UPDATE files SET fingerprint=? WHERE path=?", [fp.isEmpty ? "" : Fingerprint.encode(fp), path])
        fpCache[path] = fp
    }

    /// Best fingerprint match in the library for a new file.
    public func fingerprintMatch(_ fp: [UInt32], duration: Double?) -> (IndexedFile, Double)? {
        var rows: [IndexedFile] = []
        query("SELECT path,title,artist,isrc,duration,codec,bitrate,fingerprint FROM files WHERE fingerprint IS NOT NULL AND fingerprint != ''") { rows.append(Self.row($0)) }
        var best: (IndexedFile, Double)?
        for f in rows {
            // Cheap pre-filter: lengths must be close before comparing audio.
            if let a = duration, let b = f.duration, abs(a - b) > max(5, 0.03 * max(a, b)) { continue }
            let other = fpCache[f.path] ?? Fingerprint.decode(f.fingerprint ?? "")
            fpCache[f.path] = other
            let sim = Fingerprint.similarity(fp, other)
            if Fingerprint.isSameRecording(similarity: sim, durationA: duration, durationB: f.duration), sim > (best?.1 ?? 0) {
                best = (f, sim)
            }
        }
        return best
    }

    public func fingerprintedCount() -> Int {
        var n = 0
        query("SELECT COUNT(*) FROM files WHERE fingerprint IS NOT NULL AND fingerprint != ''") { n = Int(sqlite3_column_int($0, 0)) }
        return n
    }

    // MARK: SQLite helpers

    private static func row(_ s: OpaquePointer, offset o: Int32 = 0) -> IndexedFile {
        func text(_ i: Int32) -> String? { sqlite3_column_type(s, i) == SQLITE_NULL ? nil : String(cString: sqlite3_column_text(s, i)) }
        func dbl(_ i: Int32) -> Double? { sqlite3_column_type(s, i) == SQLITE_NULL ? nil : sqlite3_column_double(s, i) }
        func int(_ i: Int32) -> Int? { sqlite3_column_type(s, i) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(s, i)) }
        return IndexedFile(path: text(o)!, title: text(o + 1), artist: text(o + 2), isrc: text(o + 3),
                           duration: dbl(o + 4), codec: text(o + 5), bitrate: int(o + 6), fingerprint: text(o + 7))
    }

    private func exec(_ sql: String) { sqlite3_exec(db, sql, nil, nil, nil) }

    private func prepare(_ sql: String, _ args: [Any?]) -> OpaquePointer? {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK else { return nil }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, a) in args.enumerated() {
            let idx = Int32(i + 1)
            switch a {
            case let v as String: sqlite3_bind_text(s, idx, v, -1, transient)
            case let v as Int: sqlite3_bind_int64(s, idx, Int64(v))
            case let v as Int64: sqlite3_bind_int64(s, idx, v)
            case let v as Double: sqlite3_bind_double(s, idx, v)
            default: sqlite3_bind_null(s, idx)
            }
        }
        return s
    }

    private func run(_ sql: String, _ args: [Any?]) {
        guard let s = prepare(sql, args) else { return }
        sqlite3_step(s)
        sqlite3_finalize(s)
    }

    private func query(_ sql: String, _ args: [Any?] = [], row: (OpaquePointer) -> Void) {
        guard let s = prepare(sql, args) else { return }
        while sqlite3_step(s) == SQLITE_ROW { row(s) }
        sqlite3_finalize(s)
    }
}
