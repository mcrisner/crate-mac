import Foundation

public enum OpusFallback: String, CaseIterable, Codable, Sendable {
    case aiff, m4a
    public var label: String { self == .aiff ? "AIFF (lossless container)" : "M4A (AAC 256 kbps)" }
}

/// User settings, backed by UserDefaults. Secrets never go here (Keychain only).
public struct AppSettings: Sendable {
    private static let d = UserDefaults.standard

    public static var libraryFolder: URL {
        get { d.string(forKey: "libraryFolder").map { URL(fileURLWithPath: $0, isDirectory: true) } ?? Paths.defaultLibrary }
        set { d.set(newValue.path, forKey: "libraryFolder") }
    }
    public static var cookiesFile: URL? {
        get { d.string(forKey: "cookiesFile").flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } }
        set { d.set(newValue?.path, forKey: "cookiesFile") }
    }
    public static var concurrency: Int {
        get { let v = d.integer(forKey: "concurrency"); return v == 0 ? 3 : v }
        set { d.set(max(1, min(newValue, 8)), forKey: "concurrency") }
    }
    /// Opus-only sources become AIFF: rekordbox plays it, and decoding to
    /// uncompressed audio adds no second round of lossy compression.
    public static var opusFallback: OpusFallback { .aiff }
    /// Check the artist's SoundCloud for a better-sounding upload before
    /// using spotDL's YouTube Music match.
    public static var preferBestQuality: Bool {
        get { d.object(forKey: "preferBestQuality") as? Bool ?? true }
        set { d.set(newValue, forKey: "preferBestQuality") }
    }
    /// Seconds between files in an Upgrades scan.
    public static var scanPause: Double {
        get { let v = d.double(forKey: "scanPause"); return v == 0 ? 1 : v }
        set { d.set(min(max(newValue, 0.5), 10), forKey: "scanPause") }
    }
    /// Seconds within which two same-name tracks count as the same recording.
    public static var durationTolerance: Double {
        get { let v = d.double(forKey: "durationTolerance"); return v == 0 ? 10 : v }
        set { d.set(max(0.5, newValue), forKey: "durationTolerance") }
    }
}
