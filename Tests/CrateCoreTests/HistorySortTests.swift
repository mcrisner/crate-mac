import XCTest
@testable import CrateCore

final class HistorySortTests: XCTestCase {
    func e(_ t: String, _ d: Double, _ s: Stage = .ready, q: String? = nil) -> HistoryEntry {
        HistoryEntry(id: UUID(), date: Date(timeIntervalSince1970: d), title: t, artist: "z\(t)", source: .spotify, sourceURL: "", stage: s, quality: q, path: nil)
    }
    func testEveryColumnBothWays() {
        let rows = [e("b", 1, .ready, q: "AAC 128"), e("a", 3, .alreadyInLibrary), e("C", 2, .cancelled, q: "AAC 160")]
        func t(_ c: HistorySort.Column, _ asc: Bool) -> [String] { HistorySort(c, ascending: asc).sorted(rows).map(\.title) }
        XCTAssertEqual(t(.date, false), ["a", "C", "b"]); XCTAssertEqual(t(.date, true), ["b", "C", "a"])
        XCTAssertEqual(t(.title, true), ["a", "b", "C"]); XCTAssertEqual(t(.artist, false), ["C", "b", "a"])
        XCTAssertEqual(t(.quality, true), ["a", "b", "C"]); XCTAssertEqual(t(.result, true), ["a", "C", "b"])
        XCTAssertEqual(t(.source, true), ["a", "C", "b"], "ties: newest first")
    }
    func testFast() {
        let rows = (0..<5000).map { e("Track \($0 * 7919 % 5000)", Double($0)) }
        let t = Date(); _ = HistorySort(.title, ascending: true).sorted(rows)
        XCTAssertLessThan(Date().timeIntervalSince(t), 1)
    }
    func testRememberedAndReadBack() {
        let name = "crate-tests-\(UUID().uuidString)", d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        XCTAssertEqual(HistorySort.load(d), HistorySort(.date, ascending: false))
        for c in HistorySort.Column.allCases { for a in [true, false] {
            let s = HistorySort(c, ascending: a); s.save(d)
            XCTAssertEqual(HistorySort.load(d), s)
        } }
    }
}

final class UpdateCheckTests: XCTestCase {
    func testVersionOrder() {
        XCTAssertTrue(UpdateCheck.isNewer("0.1.10", than: "0.1.9")); XCTAssertTrue(UpdateCheck.isNewer("0.2", than: "0.1.9"))
        XCTAssertFalse(UpdateCheck.isNewer("0.1.1", than: "0.1.1")); XCTAssertFalse(UpdateCheck.isNewer("0.1.0", than: "0.1.1"))
        XCTAssertTrue(UpdateCheck.isNewer("1.0.0", than: "0.9.9"))
    }
}
