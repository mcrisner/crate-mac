import Foundation

/// Works out which saved playlist paths went missing because Crate replaced
/// the file. Only replacements recorded in upgrades.json or upgrades.log count.
public enum PlaylistRepair {
    public struct Row: Sendable {
        public let name: String
        public let total: Int
        public let missingBefore: Int
        public let missingAfter: Int
        public let unresolved: [String]
    }

    public struct Plan: Sendable {
        public let moves: [String: String]
        public let rows: [Row]
        public let result: [RekordboxXML.Playlist]
    }

    private struct Upgrades: Decodable {
        struct C: Decodable { var path: String; var status: String; var message: String? }
        var candidates: [C]
    }

    /// old path → new path, from Crate's own records.
    public static func recorded(upgradesJSON: Data?, log: String?, library: URL) -> [String: String] {
        var moves: [String: String] = [:]
        if let log {
            // "<date> Replaced OLD (MP3 128) with NEW (SoundCloud AAC 160) from URL; original in Trash"
            let re = try! NSRegularExpression(pattern: #"^\S+ (?:Replaced|Redownloaded) (.+) \([^()]*\) with (.+) \((?:SoundCloud [^()]*(?:\([^()]*\))?|pasted link)\) from \S+; original in Trash$"#)
            for line in log.split(separator: "\n").map(String.init) {
                guard let m = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                      let a = Range(m.range(at: 1), in: line), let b = Range(m.range(at: 2), in: line) else { continue }
                moves[library.appendingPathComponent(String(line[a])).path] = library.appendingPathComponent(String(line[b])).path
            }
        }
        if let d = upgradesJSON, let u = try? JSONDecoder().decode(Upgrades.self, from: d) {
            for c in u.candidates where c.status == "replaced" {
                guard let m = c.message, let r = m.range(of: "New file: ") else { continue }
                let dir = URL(fileURLWithPath: c.path).deletingLastPathComponent()
                moves[c.path] = dir.appendingPathComponent(String(m[r.upperBound...])).path
            }
        }
        return moves.filter { $0.key != $0.value }
    }

    public static func plan(_ lists: [RekordboxXML.Playlist], recorded: [String: String], exists: (String) -> Bool) -> Plan {
        var moves: [String: String] = [:]
        for path in Set(lists.flatMap(\.paths)) where !exists(path) {
            var cur = path
            var seen: Set<String> = [path]
            while let next = recorded[cur], seen.insert(next).inserted {
                cur = next
                if exists(cur) { break }
            }
            if cur != path, exists(cur) { moves[path] = cur }
        }
        let result = RekordboxXML.remapped(lists, moves)
        let rows = zip(lists, result).map { a, b in
            let left = b.paths.filter { !exists($0) }
            return Row(name: a.name, total: a.paths.count, missingBefore: a.paths.filter { !exists($0) }.count,
                       missingAfter: left.count, unresolved: left)
        }
        return Plan(moves: moves, rows: rows, result: result)
    }
}
