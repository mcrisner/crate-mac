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

    /// Ties are newest first.
    public func sorted(_ rows: [HistoryEntry]) -> [HistoryEntry] {
        guard column != .date else { return rows.sorted { ascending ? $0.date < $1.date : $0.date > $1.date } }
        let values = rows.map { e -> String in
            switch column {
            case .title: e.title
            case .artist: e.artist
            case .source: e.sourceName
            case .quality: e.qualityName
            case .result, .date: e.resultName
            }
        }
        // Compare each distinct text once, then sort plain numbers.
        let distinct = Set(values).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        var rank: [String: Int] = [:]
        var n = -1
        for (i, v) in distinct.enumerated() {
            if i == 0 || distinct[i - 1].localizedStandardCompare(v) != .orderedSame { n += 1 }
            rank[v] = n
        }
        let keyed = zip(rows, values).map { (e: $0, k: rank[$1] ?? 0) }
        return keyed.sorted { $0.k != $1.k ? (ascending ? $0.k < $1.k : $0.k > $1.k) : $0.e.date > $1.e.date }.map(\.e)
    }
}

extension HistoryEntry {
    /// Where the audio was downloaded from; tracks you already had say so.
    public var sourceName: String {
        if let d = downloadedFrom, !d.isEmpty { return d }
        return stage == .alreadyInLibrary ? "Already had" : source.label
    }
    public var qualityName: String { quality ?? "" }
    public var resultName: String { stage == .ready ? "Downloaded" : stage.label }
}
