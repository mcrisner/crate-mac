import Foundation
import CrateCore

// Headless runner for testing the pipeline: crate-cli <links…>
// Uses the same settings, index, staging, and library as the app.
@MainActor
func main() async {
    setvbuf(stdout, nil, _IOLBF, 0)
    let args = Array(CommandLine.arguments.dropFirst())
    let pickFirst = args.contains("--pick-first")
    let text = args.filter { !$0.hasPrefix("--") }.joined(separator: "\n")
    var picked = Set<UUID>()
    if args.contains("--repair-playlists") {
        // Read-only preview unless --apply. Run --apply only while Crate is closed.
        let fm = FileManager.default
        func flag(_ n: String, _ d: URL) -> URL { args.firstIndex(of: n).flatMap { $0 + 1 < args.count ? URL(fileURLWithPath: args[$0 + 1]) : nil } ?? d }
        let state = flag("--state", RekordboxXML.defaultStateURL), xmlURL = flag("--xml", Paths.rekordboxXML)
        let ups = flag("--upgrades", Paths.appSupport.appendingPathComponent("upgrades.json")), log = flag("--log", Paths.appSupport.appendingPathComponent("upgrades.log"))
        let lists = try! JSONDecoder().decode([RekordboxXML.Playlist].self, from: Data(contentsOf: state))
        let rec = PlaylistRepair.recorded(upgradesJSON: try? Data(contentsOf: ups), log: try? String(contentsOf: log, encoding: .utf8), library: Paths.legacyLibrary)
        let plan = PlaylistRepair.plan(lists, recorded: rec) { fm.fileExists(atPath: $0) }
        print("recorded replacements: \(rec.count); paths to remap: \(plan.moves.count)")
        for r in plan.rows { print("\(r.name): \(r.total) tracks, missing \(r.missingBefore) → \(r.missingAfter)"); r.unresolved.forEach { print("    unresolved: \($0)") } }
        if args.contains("--strip-dates") {
            for (a, b) in zip(lists, RekordboxXML.withoutDates(lists)) where a.name != b.name { print("rename: \(a.name) → \(b.name)") }
            if args.contains("--apply") {
                do { try await RekordboxXML(xmlURL: xmlURL, stateURL: state).stripDates(); print("applied") } catch { print("FAILED: \(error.localizedDescription)"); exit(1) }
            }
            return
        }
        if args.contains("--apply") {
            let x = RekordboxXML(xmlURL: xmlURL, stateURL: state)
            do { try await x.remap(plan.moves); print("applied") } catch { print("FAILED: \(error.localizedDescription)"); exit(1) }
        }
        return
    }
    let c = QueueController()
    if let i = args.firstIndex(of: "--search"), i + 1 < args.count {
        await c.bootstrap()
        let r = try! await AppleSearch.search(args[i + 1])
        for m in r.songs.prefix(8) {
            let st = await c.libraryStatus(m)
            print("song  \(m.displayArtist) – \(m.taggedTitle) [\(m.album ?? "")] \(Int(m.duration ?? 0))s \(st)".prefix(160))
        }
        for a in r.albums.prefix(5) { print("album \(a.id) \(a.artist) – \(a.title) (\(a.year ?? "")) \(a.trackCount)") }
        for a in r.artists { print("artist \(a.id) \(a.name)") }
        if let a = r.albums.first {
            let t = try! await AppleSearch.tracks(ofAlbum: a.id)
            print("first album tracks: \(t.count): " + t.prefix(4).map { "\($0.trackNumber ?? 0). \($0.title)" }.joined(separator: ", "))
        }
        return
    }
    if let i = args.firstIndex(of: "--scout"), i + 1 < args.count {
        let r = try! await AppleSearch.search(args[i + 1])
        for m in r.songs.prefix(1) {
            print("Track: \(m.displayArtist) – \(m.taggedTitle) \(Int(m.duration ?? 0))s")
            let p = await QualityScout.findBetter(for: m, handle: nil) { print("  " + $0) }
            print("  pick: \(p.map { "\($0.label) \($0.url) [\($0.format)]" } ?? "none")")
        }
        return
    }
    if let i = args.firstIndex(of: "--upgrade-test"), i + 1 < args.count {
        await c.bootstrap()
        let names = args[(i + 1)...].filter { !$0.hasPrefix("--") }
        for f in await c.index.allFiles() where names.contains(where: { f.path.localizedCaseInsensitiveContains($0) }) {
            var recs: [TagRecord] = []
            try? await Tagger.read([f.path]) { recs.append($0) }
            let rec = recs.first
            let artists = (rec?.artist ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            var meta = TrackMetadata(title: rec?.title ?? "", artists: artists, sourceURL: "", source: .soundcloud)
            meta.duration = f.duration
            let score = (f.bitrate ?? 0) / 1000
            print("\(URL(fileURLWithPath: f.path).lastPathComponent) [\(f.codec ?? "") \(score)]")
            let p = await QualityScout.findBetter(for: meta, baseline: score, margin: max(24, score / 4), trustArtists: false, handle: nil) { print("  " + $0) }
            print("  → \(p?.label ?? "no upgrade") \(p?.url ?? "")")
        }
        return
    }
    if args.contains("--resolve-sc") {
        for l in LinkDetector.detect(in: text) {
            do {
                let t = try await SoundCloudResolver.resolve(l, handle: nil, log: { _ in }) { print("note:", $0) }
                print(l.kind.rawValue, t.count, t.first?.listName ?? "-", t.first.map { "\($0.displayArtist) – \($0.title) \($0.sourceURL)" } ?? "-")
            } catch { print("ERR", l.url, error.localizedDescription) }
        }
        return
    }
    if args.contains("--bench") {
        func t(_ n: String, _ f: () async throws -> Int) async {
            let t0 = Date()
            do { let c = try await f(); print(String(format: "%@ %.2fs (%d)", n, Date().timeIntervalSince(t0), c)) } catch { print(n, "ERR", error.localizedDescription) }
        }
        await t("spotify warm") { await SpotifySearch.warm(); return 0 }
        await t("soundcloud warm") { await SoundCloudSearch.warm(); return 0 }
        for q in ["frank ocean", "-drake \"x\" é", "subtronics"] {
            await t("spotify \(q)") { let r = try await SpotifySearch.search(q); return r.tracks.count + r.albums.count + r.artists.count }
            await t("soundcloud \(q)") { let r = try await SoundCloudSearch.search(q); return r.tracks.count + r.sets.count + r.users.count }
            await t("apple \(q)") { let r = try await AppleSearch.search(q); return r.songs.count + r.albums.count + r.artists.count }
        }
        return
    }
    if let i = args.firstIndex(of: "--sp-search"), i + 1 < args.count {
        do {
            let t0 = Date(), r = try await SpotifySearch.search(args[i + 1])
            print(String(format: "%.1fs", Date().timeIntervalSince(t0)), r.tracks.count, "tracks", r.albums.count, "albums", r.artists.count, "artists")
            for t in r.tracks.prefix(3) { print("track \(t.displayArtist) – \(t.taggedTitle) [\(t.album ?? "")] \(Int(t.duration ?? 0))s \(t.sourceURL)") }
            for a in r.albums.prefix(3) { print("album \(a.title) · \(a.subtitle) · \(a.year ?? "") · \(a.trackCount)") }
            if let a = r.albums.first { let t = try await SpotifySearch.tracks(ofAlbum: a); print("album tracks \(t.count):", t.prefix(3).map { "\($0.trackNumber ?? 0). \($0.title) \($0.date ?? "-")" }) }
            if let a = r.artists.first { let t1 = Date(), d = try await SpotifySearch.albums(ofArtist: a.id); print("artist \(a.title): \(d.albums.count) of \(d.total)", String(format: "%.1fs", Date().timeIntervalSince(t1)), d.albums.prefix(3).map { "\($0.title) \($0.year ?? "") \($0.trackCount)" }) }
        } catch { print("ERR \(error.localizedDescription)") }
        return
    }
    if let i = args.firstIndex(of: "--sc-search"), i + 1 < args.count {
        do {
            let r = try await SoundCloudSearch.search(args[i + 1])
            for t in r.tracks.prefix(5) { print("track \(t.displayArtist) – \(t.title) \(Int(t.duration ?? 0))s \(t.sourceURL)") }
            for s in r.sets.prefix(4) { print("set \(s.id) \(s.title) · \(s.subtitle) · \(s.trackCount)") }
            for u in r.users { print("user \(u.id) \(u.title) \(u.subtitle)") }
            if let s = r.sets.first { let t = try await SoundCloudSearch.tracks(of: s); print("set tracks: \(t.count): " + t.prefix(3).map(\.title).joined(separator: ", ")) }
            if let u = r.users.first { let t = try await SoundCloudSearch.tracks(of: u); print("user tracks: \(t.count)") }
        } catch { print("ERR \(error.localizedDescription)") }
        return
    }
    if let i = args.firstIndex(of: "--replace-test"), i + 3 < args.count {
        let pick = QualityScout.Pick(url: args[i + 2], format: args[i + 3], label: "SoundCloud AAC 160", score: 160)
        // Test copies only: the old file goes to a "trash" folder beside it.
        let side = URL(fileURLWithPath: args[i + 1]).deletingLastPathComponent().appendingPathComponent("trash")
        guard !args[i + 1].hasPrefix(AppSettings.libraryFolder.path) else { print("refusing to run on the library"); exit(1) }
        try? FileManager.default.createDirectory(at: side, withIntermediateDirectories: true)
        var rep = FileReplacer()
        rep.stagingRoot = side
        rep.trash = { u in let t = side.appendingPathComponent(u.lastPathComponent); try FileManager.default.moveItem(at: u, to: t); return t }
        do { let dst = try await rep.replace(old: URL(fileURLWithPath: args[i + 1]), title: "", artist: "", pick: pick, matchAudio: !args.contains("--anyway")); print("REPLACED → \(dst.path)") }
        catch { print("FAILED: \(error.localizedDescription)") }
        return
    }
    if args.contains("--preview") {
        for l in LinkDetector.detect(in: text) {
            let t0 = Date()
            do { let p = try await LinkPreviewer.fetch(l); print(String(format: "%.2fs ", Date().timeIntervalSince(t0)) + "\(p.title) | \(p.subtitle ?? "-") | \(p.detail ?? "-") | art:\(p.artworkURL != nil)") }
            catch { print("FAIL \(l.url): \(error.localizedDescription)") }
        }
        return
    }
    if args.contains("--dedupe-xml") {
        try? await c.xml.dedupeByName()
        print("rekordbox XML rewritten"); return
    }
    await c.bootstrap()
    guard c.ready else {
        print("Not ready: missing \(c.missingRequired.map(\.id.title))"); exit(1)
    }
    print("Index: \(c.indexStatus)")
    c.add(text: text)
    var printed: [UUID: Int] = [:]
    while true {
        for item in c.items {
            let n = printed[item.id] ?? 0
            for line in item.log.dropFirst(n) { print("[\(item.link.source.label)] \(line)") }
            printed[item.id] = item.log.count
        }
        if pickFirst {
            for item in c.items where !picked.contains(item.id) {
                if case .pickCandidate(let cands)? = item.decision, let first = cands.first {
                    picked.insert(item.id)
                    print("[cli] picking candidate: \(first.title) (\(first.url))")
                    c.useSource(first.url, for: item)
                }
            }
        }
        let busy = c.items.contains { $0.stage == .queued || $0.stage.isActive }
        let pendingBatch = c.batches.contains { $0.summary == nil }
        if !busy && !pendingBatch { break }
        try? await Task.sleep(for: .milliseconds(300))
    }
    for b in c.batches {
        print("\n## \(b.title): \(b.summary ?? "-")")
        for n in b.notes { print("   note: \(n)") }
    }
    for item in c.items {
        print("\n== \(item.title) — \(item.subtitle)\n   stage: \(item.stage.label)  quality: \(item.probe?.badge ?? "-")  flags: \(item.flags)\n   message: \(item.message ?? "-")\n   file: \(item.finalPath?.path ?? item.existingFile?.path ?? "-")")
    }
}
await main()
