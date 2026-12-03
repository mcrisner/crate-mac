import Foundation

/// Remembers which files a scan has already checked (path + modification
/// time), across restarts.
public struct ScanMemory: Codable, Sendable, Equatable {
    public private(set) var checked: [String: Double] = [:]
    /// Files a Rescan Everything still has to re-check. Empty otherwise.
    public private(set) var rescanLeft: Set<String> = []
    /// The last scan was stopped (or Crate quit) before it finished.
    public private(set) var interrupted = false

    public init(checked: [String: Double] = [:]) { self.checked = checked }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        checked = try c.decodeIfPresent([String: Double].self, forKey: .checked) ?? [:]
        rescanLeft = try c.decodeIfPresent(Set<String>.self, forKey: .rescanLeft) ?? []
        interrupted = try c.decodeIfPresent(Bool.self, forKey: .interrupted) ?? false
    }

    public func isScanned(_ path: String, mtime: Double) -> Bool {
        guard !rescanLeft.contains(path), let m = checked[path] else { return false }
        return abs(m - mtime) < 0.01
    }

    public mutating func begin(rescan paths: [String]? = nil) {
        interrupted = true
        if let paths { rescanLeft = Set(paths) }
    }

    /// The search for this file succeeded.
    public mutating func mark(_ path: String, mtime: Double) {
        checked[path] = mtime
        rescanLeft.remove(path)
    }

    /// The search failed: the next scan tries the file again.
    public mutating func searchFailed(_ path: String) {
        checked[path] = nil
        rescanLeft.remove(path)
    }

    /// A replaced file counts as scanned under its new path.
    public mutating func replaced(_ old: String, with new: String, mtime: Double) {
        if old != new { checked[old] = nil; rescanLeft.remove(old) }
        mark(new, mtime: mtime)
    }

    public mutating func finish() {
        interrupted = false
        rescanLeft = []
    }
}
