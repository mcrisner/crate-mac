import XCTest
@testable import CrateCore

@MainActor
final class ClearTests: XCTestCase {
    func testClearKeepsBatchMembersAndOrder() {
        let c = QueueController()
        let link = LinkDetector.parse("https://open.spotify.com/playlist/abc")!
        let m = (0..<3).map { i -> QueueItem in let q = QueueItem(link: link); q.position = i; return q }
        m[0].stage = .ready; m[0].finalPath = URL(fileURLWithPath: "/a"); m[1].stage = .queued; m[2].stage = .alreadyInLibrary
        let b = Batch(link: link, title: "t", itemIDs: m.map(\.id))
        c.load(b, m)
        c.clearFinished()
        XCTAssertEqual(c.visibleItems(in: b).map(\.id), [m[1].id])
        XCTAssertEqual(c.items(in: b).map(\.id), m.map(\.id))
        XCTAssertTrue(c.completedItems.isEmpty)
    }

    func testFinishedBatchIsForgottenOnceCleared() {
        let c = QueueController()
        let link = LinkDetector.parse("https://open.spotify.com/playlist/abc")!
        let q = QueueItem(link: link); q.stage = .ready
        let b = Batch(link: link, title: "t", itemIDs: [q.id]); b.summary = "1/1 done"
        c.load(b, [q]); c.clearFinished()
        XCTAssertTrue(c.batches.isEmpty)
    }
}
