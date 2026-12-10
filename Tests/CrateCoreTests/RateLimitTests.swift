import XCTest
@testable import CrateCore

final class RateLimitTests: XCTestCase {
    func testDetects() {
        for t in ["ERROR: HTTP Error 429: Too Many Requests", "429 Client Error: for url", "Your application has reached a rate/request limit, Too many requests",
                  "ERROR: [youtube] x: Sign in to confirm you’re not a bot", "Sign in to confirm you're not a bot", "status code 429", "rate limited"] {
            XCTAssertTrue(RateLimit.matches(t), t)
        }
        for t in ["Downloading 429 of 900", "https://x/tracks/1429429", "Sign in to confirm your age", "LookupError: No results found", "HTTP Error 404"] {
            XCTAssertFalse(RateLimit.matches(t), t)
        }
        XCTAssertEqual(RateLimit.retryAfter("Retry-After: 86400"), 86400)
        XCTAssertEqual(FailureKind.classify("track 429 LookupError"), .noMatch)
        XCTAssertNotNil(RateLimit.from(ProcessError(command: "yt-dlp", result: ProcessResult(exitCode: 1, stdout: "", stderr: "HTTP Error 429\n" + String(repeating: "x\n", count: 30)))))
    }
    func testBackoffSlowsAndRecovers() {
        var b = Backoff()
        XCTAssertEqual(b.allowed(6), 6)
        XCTAssertEqual(b.hit(retryAfter: nil, limit: 6), 30); XCTAssertEqual(b.allowed(6), 5)
        XCTAssertEqual(b.hit(retryAfter: 600, limit: 6), 600); XCTAssertEqual(b.allowed(6), 4)
        for _ in 0..<20 { _ = b.hit(retryAfter: nil, limit: 6) }
        XCTAssertEqual(b.hit(retryAfter: nil, limit: 6), 900); XCTAssertEqual(b.allowed(6), 1)
        for _ in 0..<5 { b.ok(limit: 6) }
        XCTAssertEqual(b.allowed(6), 2)
        for _ in 0..<500 { b.ok(limit: 6) }
        XCTAssertEqual(b, { var n = Backoff(); for _ in 0..<1 { n.ok(limit: 6) }; return n }()); XCTAssertEqual(b.allowed(6), 6)
    }

    @MainActor
    func testScannerRetriesSameFileAndPassesOtherErrors() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("crate-rl-\(UUID().uuidString)")
        let name = "crate-tests-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: name) }
        let s = UpgradeScanner(index: LibraryIndex(folder: dir), stateURL: dir.appendingPathComponent("u.json"), defaults: UserDefaults(suiteName: name)!)
        s.waitScale = 0.001
        var n = 0
        let r = try await s.waitingOutLimits { () -> Int in n += 1; if n < 4 { throw ResolveError.engine("HTTP Error 429") }; return n }
        XCTAssertEqual(r, 4); XCTAssertNil(s.waitingUntil)
        do { _ = try await s.waitingOutLimits { () -> Int in throw ResolveError.notFound("Lengths differ") }; XCTFail() } catch {}
        s.waitScale = 100
        let t = Task { try await s.waitingOutLimits { () -> Int in throw ResolveError.engine("too many requests") } }
        try await Task.sleep(for: .milliseconds(50)); XCTAssertNotNil(s.waitingUntil); t.cancel()
        do { _ = try await t.value; XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
    }

    @MainActor
    func testQueuedTrackWaitsInsteadOfFailing() {
        let c = QueueController()
        c.attentionURL = FileManager.default.temporaryDirectory.appendingPathComponent("crate-att-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: c.attentionURL) }
        let q = QueueItem(link: LinkDetector.parse("https://open.spotify.com/track/abc")!)
        q.stage = .downloading
        c.load(Batch(link: q.link, title: "t", itemIDs: [q.id]), [q])
        c.waitAndRetry(q, .rateLimited(retryAfter: 120, output: ""))
        XCTAssertEqual(q.stage, .queued); XCTAssertNil(q.failureStep); XCTAssertTrue(c.attentionItems.isEmpty)
        XCTAssertEqual(c.queuePausedUntil!.timeIntervalSinceNow, 120, accuracy: 2)
        let first = c.queuePausedUntil
        c.waitAndRetry(q, .rateLimited(retryAfter: nil, output: ""))
        XCTAssertEqual(c.queuePausedUntil, first, "a second hit while paused doesn't extend it")
        c.resumeQueueNow(); XCTAssertNil(c.queuePausedUntil)
    }
}
