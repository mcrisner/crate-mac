import Foundation

/// History's sort, saved between launches.
public struct HistorySort: Codable, Equatable, Sendable {
    public enum Column: String, Codable, CaseIterable, Sendable { case title, artist, source, quality, result, date }
    public var column: Column
    public var ascending: Bool
    public init(_ column: Column = .date, ascending: Bool = false) { self.column = column; self.ascending = ascending }

    static let key = "historySort"
    public static func load(_ d: UserDefaults = .standard) -> HistorySort {
        d.data(forKey: key).flatMap { try? JSONDecoder().decode(HistorySort.self, from: $0) } ?? HistorySort()
    }
    public func save(_ d: UserDefaults = .standard) { d.set(try? JSONEncoder().encode(self), forKey: Self.key) }

    public var comparators: [KeyPathComparator<HistoryEntry>] {
        let o: SortOrder = ascending ? .forward : .reverse
        let newest = KeyPathComparator(\HistoryEntry.date, order: .reverse)
        switch column {
        case .title: return [.init(\.title, comparator: .localizedStandard, order: o), newest]
        case .artist: return [.init(\.artist, comparator: .localizedStandard, order: o), newest]
        case .source: return [.init(\.sourceName, comparator: .localizedStandard, order: o), newest]
        case .quality: return [.init(\.qualityName, comparator: .localizedStandard, order: o), newest]
        case .result: return [.init(\.resultName, comparator: .localizedStandard, order: o), newest]
        case .date: return [.init(\.date, order: o)]
        }
    }

    /// Reads back the column the table header was clicked on.
    public init(_ order: [KeyPathComparator<HistoryEntry>]) {
        guard let f = order.first else { self.init(); return }
        let c: Column = switch f.keyPath {
        case \HistoryEntry.title: .title
        case \HistoryEntry.artist: .artist
        case \HistoryEntry.sourceName: .source
        case \HistoryEntry.qualityName: .quality
        case \HistoryEntry.resultName: .result
        default: .date
        }
        self.init(c, ascending: f.order == .forward)
    }
}

extension HistoryEntry {
    public var sourceName: String { source.label }
    public var qualityName: String { quality ?? "" }
    public var resultName: String { stage == .ready ? "Downloaded" : stage.label }
}
