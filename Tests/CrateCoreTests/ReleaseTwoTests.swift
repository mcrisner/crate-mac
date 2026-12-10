import XCTest
@testable import CrateCore

@MainActor
final class ReleaseTwoTests: XCTestCase {
    func testDownloadOrigin() {
        XCTAssertEqual(QueueController.origin(of: "https://music.youtube.com/watch?v=x"), "YouTube Music")
        XCTAssertEqual(QueueController.origin(of: "https://www.youtube.com/watch?v=x"), "YouTube")
        XCTAssertEqual(QueueController.origin(of: "https://soundcloud.com/a/b"), "SoundCloud")
        XCTAssertEqual(QueueController.origin(of: "https://artist.bandcamp.com/track/x"), "Bandcamp")
        XCTAssertNil(QueueController.origin(of: nil))
    }

    func testTrackCount() {
        XCTAssertEqual(QueueController.trackCount(1), "1 track")
        XCTAssertEqual(QueueController.trackCount(797), "797 tracks")
    }

    func testOldHistoryStillReads() throws {
        let old = #"[{"id":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F","date":0,"title":"T","artist":"A","source":"spotify","sourceURL":"u","stage":"alreadyInLibrary"}]"#
        let e = try JSONDecoder().decode([HistoryEntry].self, from: Data(old.utf8))
        XCTAssertNil(e[0].downloadedFrom)
        XCTAssertEqual(e[0].sourceName, "Already had")
    }
}
