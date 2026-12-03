import XCTest
@testable import CrateCore

final class HistorySortTests: XCTestCase {
    func e(_ t: String, _ d: Double, _ s: Stage = .ready, q: String? = nil) -> HistoryEntry {
        HistoryEntry(id: UUID(), date: Date(timeIntervalSince1970: d), title: t, artist: "z\(t)", source: .spotify, sourceURL: "", stage: s, quality: q, path: nil)
    }
    func testEveryColumnBothWays() {
        let rows = [e("b", 1, .ready, q: "AAC 128"), e("a", 3, .alreadyInLibrary), e("C", 2, .cancelled, q: "AAC 160")]
        func t(_ c: HistorySort.Column, _ asc: Bool) -> [String] { rows.sorted(using: HistorySort(c, ascending: asc).comparators).map(\.title) }
        XCTAssertEqual(t(.date, false), ["a", "C", "b"]); XCTAssertEqual(t(.date, true), ["b", "C", "a"])
        XCTAssertEqual(t(.title, true), ["a", "b", "C"]); XCTAssertEqual(t(.artist, false), ["C", "b", "a"])
        XCTAssertEqual(t(.quality, true), ["a", "b", "C"]); XCTAssertEqual(t(.result, true), ["a", "C", "b"])
        XCTAssertEqual(t(.source, true), ["a", "C", "b"], "ties: newest first")
    }
    func testRememberedAndReadBack() {
        let name = "crate-tests-\(UUID().uuidString)", d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        XCTAssertEqual(HistorySort.load(d), HistorySort(.date, ascending: false))
        for c in HistorySort.Column.allCases { for a in [true, false] {
            let s = HistorySort(c, ascending: a); s.save(d)
            XCTAssertEqual(HistorySort.load(d), s); XCTAssertEqual(HistorySort(s.comparators), s)
        } }
    }
}
