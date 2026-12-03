import XCTest
@testable import CrateCore

final class PlaylistTests: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("crate-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func list(_ p: [String]) -> RekordboxXML.Playlist { .init(id: UUID(), name: "L", paths: p, created: Date()) }

    func testRemapFollowsChainsKeepsOrderAndUnresolved() {
        let out = RekordboxXML.remapped([list(["/a", "/x", "/a", "/gone"])], ["/a": "/b", "/b": "/c"])
        XCTAssertEqual(out[0].paths, ["/c", "/x", "/c", "/gone"])
        XCTAssertEqual(RekordboxXML.remapped([list(["/a"])], ["/a": "/b", "/b": "/a"])[0].paths, ["/b"])
    }

    func testRecordedParsesBothSources() {
        let lib = URL(fileURLWithPath: "/lib")
        let log = "2026-11-28T22:40:00Z Replaced A - B (X Remix).mp3 (MP3 128) with A - B (X Remix).m4a (SoundCloud AAC 160) from https://s/x; original in Trash\n2026 junk\n2026-11-28T22:40:00Z Replaced C.mp3 (MP3 128) with C.wav (SoundCloud original (WAV)) from https://s/y; original in Trash"
        let json = #"{"candidates":[{"path":"/lib/D.mp3","status":"replaced","message":"Replaced. Old file is in the Trash. New file: D.m4a"},{"path":"/lib/E.mp3","status":"failed","message":"New file: E.m4a"}]}"#
        let m = PlaylistRepair.recorded(upgradesJSON: Data(json.utf8), log: log, library: lib)
        XCTAssertEqual(m, ["/lib/A - B (X Remix).mp3": "/lib/A - B (X Remix).m4a", "/lib/C.mp3": "/lib/C.wav", "/lib/D.mp3": "/lib/D.m4a"])
    }

    func testPlanOnlyRemapsProvenMissing() {
        let disk: Set = ["/keep.mp3", "/new.m4a", "/lookalike.m4a"]
        let p = PlaylistRepair.plan([list(["/keep.mp3", "/old.mp3", "/lookalike.mp3"])],
                                    recorded: ["/keep.mp3": "/new.m4a", "/old.mp3": "/new.m4a"]) { disk.contains($0) }
        XCTAssertEqual(p.result[0].paths, ["/keep.mp3", "/new.m4a", "/lookalike.mp3"])
        XCTAssertEqual(p.rows[0].missingBefore, 2)
        XCTAssertEqual(p.rows[0].unresolved, ["/lookalike.mp3"])
    }

    func testRemapWritesStateAndXMLAndKeepsUnresolved() async throws {
        let new = dir.appendingPathComponent("n.m4a"); try Data().write(to: new)
        let state = dir.appendingPathComponent("s.json"), xml = dir.appendingPathComponent("x.xml")
        try JSONEncoder().encode([list(["/old.mp3", "/gone.mp3"])]).write(to: state)
        let r = RekordboxXML(xmlURL: xml, stateURL: state, readTags: { _ in [:] })
        try await r.remap(["/old.mp3": new.path])
        let saved = try JSONDecoder().decode([RekordboxXML.Playlist].self, from: Data(contentsOf: state))
        XCTAssertEqual(saved[0].paths, [new.path, "/gone.mp3"])
        let text = try String(contentsOf: xml, encoding: .utf8)
        XCTAssertTrue(text.contains("n.m4a")); XCTAssertFalse(text.contains("gone.mp3"))
    }

    func testNamesAndReimports() async throws {
        let r = RekordboxXML(xmlURL: dir.appendingPathComponent("x.xml"), stateURL: dir.appendingPathComponent("s.json"), readTags: { _ in [:] })
        let a = try await r.upsert(id: UUID(), name: "afters", link: "L1", paths: ["/1"])
        let again = try await r.upsert(id: UUID(), name: "afters", link: "L1", paths: ["/1", "/2"])
        let other = try await r.upsert(id: UUID(), name: "afters", link: "L2", paths: ["/9"])
        let renamed = try await r.upsert(id: UUID(), name: "afters 2", link: "L1", paths: ["/2"])
        XCTAssertEqual([a, again, other, renamed], ["afters", "afters", "afters (2)", "afters 2"])
        let s = await r.saved(); XCTAssertEqual(s.map(\.paths), [["/2"], ["/9"]])
    }
    func testSelectionsAdd() async throws {
        let r = RekordboxXML(xmlURL: dir.appendingPathComponent("x.xml"), stateURL: dir.appendingPathComponent("s.json"), readTags: { _ in [:] })
        let id = UUID()
        try await r.upsert(id: id, name: "A (selection)", link: "L#selection", adding: true, paths: ["/1"])
        try await r.upsert(id: id, name: "A (selection)", link: "L#selection", adding: true, paths: ["/1", "/2"])
        let id2 = UUID()
        try await r.upsert(id: id2, name: "A (selection)", link: "L#selection", adding: true, paths: ["/2", "/3"])
        try await r.upsert(id: id2, name: "A (selection)", link: "L#selection", adding: true, paths: ["/2", "/3"])
        let s = await r.saved(); XCTAssertEqual(s.map(\.paths), [["/1", "/2", "/3"]])
    }
    func testOldSaveAdoptedOnlyWithSharedTracks() async throws {
        let state = dir.appendingPathComponent("s.json")
        try Data(#"[{"id":"\#(UUID().uuidString)","name":"2026-11-28 – afters","paths":["/1"],"created":0}]"#.utf8).write(to: state)
        let r = RekordboxXML(xmlURL: dir.appendingPathComponent("x.xml"), stateURL: state, readTags: { _ in [:] })
        try await r.stripDates()
        let other = try await r.upsert(id: UUID(), name: "afters", link: "L2", paths: ["/9"])
        let same = try await r.upsert(id: UUID(), name: "afters", link: "L1", paths: ["/1", "/2"])
        XCTAssertEqual([other, same], ["afters (2)", "afters"])
    }
    func testWithoutDates() {
        let l = ["2026-11-28 – a", "2026-11-29 – a", "b – c"].map { RekordboxXML.Playlist(id: UUID(), name: $0, paths: [], created: Date()) }
        XCTAssertEqual(RekordboxXML.withoutDates(l).map(\.name), ["a", "a (2)", "b – c"])
    }

    func testUnreadableStateIsNeverOverwritten() async throws {
        let state = dir.appendingPathComponent("s.json"); try Data("junk".utf8).write(to: state)
        let r = RekordboxXML(xmlURL: dir.appendingPathComponent("x.xml"), stateURL: state, readTags: { _ in [:] })
        do { try await r.upsert(id: UUID(), name: "n", paths: ["/a"]); XCTFail("should throw") } catch {}
        XCTAssertEqual(try String(contentsOf: state, encoding: .utf8), "junk")
    }
}
