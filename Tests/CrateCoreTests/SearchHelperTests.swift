import XCTest
@testable import CrateCore

final class SearchHelperTests: XCTestCase {
    func make(_ body: String, timeout: Double = 3) throws -> SearchHelper {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/python3") || FileManager.default.isExecutableFile(atPath: Paths.python.path) else { throw XCTSkip("no python") }
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("h-\(UUID().uuidString).py")
        addTeardownBlock { try? FileManager.default.removeItem(at: u) }
        return SearchHelper(u, "import sys,json,os,time\nn=0\nfor line in sys.stdin:\n    q=json.loads(line); a=q['args'][0]; n+=1\n" + body, timeout: timeout)
    }
    let reply = "    print('noise'); print('CRATE '+json.dumps({'id':q['id'],'out':{'a':a,'n':n,'pid':os.getpid()}}),flush=True)\n"

    func testReusedInOrder() async throws {
        let h = try make(reply)
        let a = try await h.call(["x"]), b = try await h.call(["é \"y\""])
        XCTAssertEqual(a["pid"] as? Int, b["pid"] as? Int); XCTAssertEqual(b["a"] as? String, "é \"y\""); XCTAssertEqual(b["n"] as? Int, 2)
        await h.stop()
    }
    func testRestartsAfterScriptDies() async throws {
        let h = try make("    if a=='die': os._exit(1)\n" + reply)
        _ = try await h.call(["x"])
        do { _ = try await h.call(["die"]); XCTFail() } catch {}
        let again = try await h.call(["x"])
        XCTAssertEqual(again["n"] as? Int, 1)
        await h.stop()
    }
    func testTimesOutAndRecovers() async throws {
        let h = try make("    if a=='hang': time.sleep(30)\n" + reply, timeout: 0.5)
        do { _ = try await h.call(["hang"]); XCTFail() } catch {}
        let ok = try await h.call(["x"]); XCTAssertEqual(ok["a"] as? String, "x")
        await h.stop()
    }
    func testCancelledRequestIsSkipped() async throws {
        let h = try make("    time.sleep(0.4)\n" + reply)
        let a = Task { try await h.call(["1"]) }
        try await Task.sleep(for: .milliseconds(100))
        let b = Task { try await h.call(["2"]) }; b.cancel()
        let c = try await h.call(["3"])
        _ = try await a.value
        XCTAssertEqual(c["n"] as? Int, 2)
        await h.stop()
    }
}
