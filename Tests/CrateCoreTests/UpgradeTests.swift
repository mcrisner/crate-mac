import XCTest
@testable import CrateCore

final class ScanMemoryTests: XCTestCase {
    func testPathAndMtime() {
        var m = ScanMemory(); m.mark("/a", mtime: 10)
        XCTAssertTrue(m.isScanned("/a", mtime: 10)); XCTAssertFalse(m.isScanned("/a", mtime: 11)); XCTAssertFalse(m.isScanned("/b", mtime: 10))
        m.searchFailed("/a"); XCTAssertFalse(m.isScanned("/a", mtime: 10))
    }
    func testReplacedCountsUnderNewPath() {
        var m = ScanMemory(); m.mark("/a.mp3", mtime: 1); m.replaced("/a.mp3", with: "/a.m4a", mtime: 2)
        XCTAssertTrue(m.isScanned("/a.m4a", mtime: 2)); XCTAssertFalse(m.isScanned("/a.mp3", mtime: 1))
        m.replaced("/a.m4a", with: "/a.m4a", mtime: 3); XCTAssertTrue(m.isScanned("/a.m4a", mtime: 3))
    }
    func testRescanKeepsMemoryAndSurvivesRestart() throws {
        var m = ScanMemory(); m.mark("/a", mtime: 1); m.mark("/b", mtime: 1)
        m.begin(rescan: ["/a", "/b"])
        XCTAssertEqual(m.checked.count, 2)
        XCTAssertFalse(m.isScanned("/a", mtime: 1))
        m.mark("/a", mtime: 1)
        var n = try JSONDecoder().decode(ScanMemory.self, from: JSONEncoder().encode(m))
        XCTAssertTrue(n.interrupted); XCTAssertTrue(n.isScanned("/a", mtime: 1)); XCTAssertFalse(n.isScanned("/b", mtime: 1))
        n.begin(); XCTAssertEqual(n.rescanLeft, ["/b"])
        n.mark("/b", mtime: 1); n.finish()
        XCTAssertFalse(n.interrupted); XCTAssertTrue(n.isScanned("/b", mtime: 1))
    }
}

@MainActor
final class UpgradeScannerTests: XCTestCase {
    var dir: URL!
    let suite = "crate-tests-\(UUID().uuidString)"
    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("crate-up-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir); UserDefaults.standard.removePersistentDomain(forName: suite)
    }
    func make() -> UpgradeScanner {
        UpgradeScanner(index: LibraryIndex(folder: dir), stateURL: dir.appendingPathComponent("u.json"), defaults: UserDefaults(suiteName: suite)!)
    }
    func testOldStateLoadsClearKeepsTheRest() throws {
        func c(_ p: String, _ s: String) -> String { #"{"path":"\#(p)","title":"t","artist":"a","current":"MP3 128","currentScore":128,"pick":{"url":"u","format":"f","label":"l","score":160},"status":"\#(s)"}"# }
        let json = #"{"candidates":[\#(["found","replacing","replaced","failed","ignored"].map { c("/\($0)", $0) }.joined(separator: ","))],"checked":{"/x":5}}"#
        try Data(json.utf8).write(to: dir.appendingPathComponent("u.json"))
        let s = make()
        XCTAssertTrue(s.memory.isScanned("/x", mtime: 5)); XCTAssertFalse(s.canResume)
        s.clear()
        XCTAssertEqual(s.candidates.map(\.path), ["/found", "/replacing", "/ignored"])
        let again = make()
        XCTAssertEqual(again.candidates.count, 3); XCTAssertTrue(again.memory.isScanned("/x", mtime: 5))
    }
    func testNothingToScanSaysSoWithoutProgress() async throws {
        let s = make()
        s.start()
        for _ in 0..<50 where s.notice == nil { XCTAssertFalse(s.scanning); try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNotNil(s.notice); XCTAssertFalse(s.scanning); XCTAssertFalse(s.canResume); XCTAssertNotNil(s.lastScan)
    }
    func testAutoReplaceRemembered() {
        let s = make(); XCTAssertFalse(s.autoReplace); s.autoReplace = true
        XCTAssertTrue(make().autoReplace); make().autoReplace = false; XCTAssertFalse(make().autoReplace)
    }
    func testDisplayArtist() {
        let p = QualityScout.Pick(url: "", format: "", label: "", score: 0)
        XCTAssertEqual(UpgradeCandidate(path: "/l/1tbsp, Soltera - Soulseek.mp3", title: "", artist: "1tbsp/Soltera", current: "", currentScore: 0, pick: p).displayArtist, "1tbsp, Soltera")
        XCTAssertEqual(UpgradeCandidate(path: "/l/AC-DC - X.mp3", title: "", artist: "AC/DC", current: "", currentScore: 0, pick: p).displayArtist, "AC/DC")
    }
}

/// Real ffmpeg/fpcalc/mutagen on generated temp files; never the library.
final class FileReplacerTests: XCTestCase {
    var dir: URL!
    let pick = QualityScout.Pick(url: "https://example.com/x", format: "f", label: "SoundCloud AAC 160", score: 160)
    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("crate-rep-\(UUID().uuidString)")
        for d in ["lib", "trash", "src"] { try FileManager.default.createDirectory(at: dir.appendingPathComponent(d), withIntermediateDirectories: true) }
        guard Paths.tool("ffmpeg") != nil, Paths.tool("fpcalc") != nil, FileManager.default.isExecutableFile(atPath: Paths.python.path) else { throw XCTSkip("tools missing") }
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    /// Sweeping noise-like tone, distinct per `expr`.
    func audio(_ path: String, _ expr: String, seconds: Int = 70) async throws -> URL {
        let u = dir.appendingPathComponent(path)
        try await ProcessRunner.runChecked(Paths.tool("ffmpeg")!, ["-v", "error", "-y", "-f", "lavfi", "-i", "aevalsrc='\(expr)':d=\(seconds):s=44100", "-b:a", "128k", u.path])
        return u
    }
    let a = "0.4*sin(2*PI*(220+110*floor(mod(t*2,7)))*t)+0.2*sin(2*PI*(660+90*floor(mod(t*3,5)))*t)"
    let b = "0.4*sin(2*PI*(310+170*floor(mod(t*5,9)))*t)+0.3*sin(2*PI*(1200+230*floor(mod(t*1.3,4)))*t)"

    func replacer(_ src: URL) -> FileReplacer {
        var r = FileReplacer()
        let trashDir = dir.appendingPathComponent("trash")
        r.stagingRoot = dir.appendingPathComponent("staging")
        r.download = { _, d in let t = d.appendingPathComponent("download." + src.pathExtension); try FileManager.default.copyItem(at: src, to: t); return t }
        r.trash = { u in let t = trashDir.appendingPathComponent(u.lastPathComponent); try FileManager.default.moveItem(at: u, to: t); return t }
        return r
    }
    func old() async throws -> URL {
        let u = try await audio("lib/A - T.mp3", a)
        var m = TrackMetadata(title: "T", artists: ["A"], sourceURL: "", source: .soundcloud); m.album = "Alb"; m.genre = "House"
        _ = try await Tagger.write(m, comment: "c", artwork: nil, to: u)
        return u
    }
    func exists(_ p: String) -> Bool { FileManager.default.fileExists(atPath: dir.appendingPathComponent(p).path) }

    func testReplaceKeepsTagsAndTrashesOld() async throws {
        let o = try await old(), n = try await audio("src/n.m4a", a)
        let dst = try await replacer(n).replace(old: o, title: "", artist: "", pick: pick, matchAudio: true)
        XCTAssertEqual(dst.lastPathComponent, "A - T.m4a"); XCTAssertTrue(exists("trash/A - T.mp3")); XCTAssertFalse(exists("lib/A - T.mp3"))
        var rec: TagRecord?; try await Tagger.read([dst.path]) { rec = $0 }
        XCTAssertEqual(rec?.title, "T"); XCTAssertEqual(rec?.album, "Alb"); XCTAssertEqual(rec?.genre, "House")
    }
    func fails(_ r: FileReplacer, _ o: URL, match: Bool, _ what: String) async {
        do { _ = try await r.replace(old: o, title: "", artist: "", pick: pick, matchAudio: match); XCTFail("should fail: \(what)") } catch {}
        XCTAssertTrue(exists("lib/A - T.mp3"), what)
    }
    func testMismatchRefusedButRedownloadAllowed() async throws {
        let o = try await old(), n = try await audio("src/n.m4a", b)
        await fails(replacer(n), o, match: true, "fingerprint")
        let dst = try await replacer(n).replace(old: o, title: "", artist: "", pick: pick, matchAudio: false)
        XCTAssertEqual(dst.pathExtension, "m4a"); XCTAssertTrue(exists("trash/A - T.mp3"))
    }
    func testBrokenPreviewAndFailedDownloadLeaveFile() async throws {
        let o = try await old()
        let junk = dir.appendingPathComponent("src/j.m4a"); try Data("not audio".utf8).write(to: junk)
        await fails(replacer(junk), o, match: false, "junk")
        await fails(replacer(try await audio("src/p.m4a", a, seconds: 20)), o, match: false, "preview")
        var r = replacer(junk); r.download = { _, _ in throw DownloadError.engine("down") }
        await fails(r, o, match: false, "download")
        XCTAssertFalse(exists("trash/A - T.mp3"))
    }
    func testNeverOverwritesAndRestoresOnFailure() async throws {
        let o = try await old(), n = try await audio("src/n.m4a", a)
        let other = dir.appendingPathComponent("lib/A - T.m4a"); try Data("mine".utf8).write(to: other)
        await fails(replacer(n), o, match: true, "collision")
        XCTAssertEqual(try String(contentsOf: other, encoding: .utf8), "mine")
        try FileManager.default.removeItem(at: other)
        var r = replacer(n); r.move = { _, _ in throw CocoaError(.fileWriteUnknown) }
        await fails(r, o, match: true, "move")
        XCTAssertFalse(exists("trash/A - T.mp3"))
    }
    func testSameExtension() async throws {
        let o = try await old(), n = try await audio("src/n.mp3", a)
        let dst = try await replacer(n).replace(old: o, title: "", artist: "", pick: pick, matchAudio: true)
        XCTAssertEqual(dst.path, o.path); XCTAssertTrue(exists("trash/A - T.mp3"))
    }
}
