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

@MainActor
final class EnqueueTests: XCTestCase {
    func testOwnedTracksStayOutOfTheQueueButInThePlaylist() {
        let c = QueueController()
        c.attentionURL = FileManager.default.temporaryDirectory.appendingPathComponent("crate-eq-\(UUID().uuidString).json")
        let t = ["a", "b", "c"].map { TrackMetadata(title: $0, artists: ["X"], sourceURL: "https://soundcloud.com/x/\($0)", source: .soundcloud) }
        let owned = IndexedFile(path: "/lib/b.m4a", title: "b", artist: "X", isrc: nil, duration: 1, codec: "aac", bitrate: 160_000, fingerprint: nil)
        let ref = CollectionRef(id: "1", kind: .soundcloudSet, title: "Set", subtitle: "", year: nil, trackCount: 3, artworkURL: nil, url: URL(string: "https://soundcloud.com/x/sets/s")!)
        c.enqueue(t, collection: ref, total: 3, inLibrary: [t[1].sourceURL: owned])
        XCTAssertEqual(c.items.map { $0.metadata!.title }, ["a", "c"])
        let b = c.batches[0]
        XCTAssertEqual(c.items(in: b).map { $0.metadata!.title }, ["a", "b", "c"])
        XCTAssertEqual(c.items(in: b)[1].existingFile?.path, "/lib/b.m4a")
        XCTAssertEqual(b.title, "Set"); XCTAssertTrue(c.lastNotice!.contains("1 already in library"))
    }
}
