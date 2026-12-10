import Foundation

public enum OpusFallback: String, CaseIterable, Codable, Sendable {
    case aiff, m4a
    public var label: String { self == .aiff ? "AIFF (lossless container)" : "M4A (AAC 256 kbps)" }
}

/// User settings, backed by UserDefaults. Secrets never go here (Keychain only).
public struct AppSettings: Sendable {
    private static let d = UserDefaults.standard

    /// Before 0.1.2 the default was ~/Music/library. An install that already
    /// has a library index keeps that folder; new installs use ~/Music/crate.
    public static func pinLegacyLibraryIfNeeded() {
        guard d.string(forKey: "libraryFolder") == nil,
              FileManager.default.fileExists(atPath: Paths.indexDB.path),
              FileManager.default.fileExists(atPath: Paths.legacyLibrary.path) else { return }
        d.set(Paths.legacyLibrary.path, forKey: "libraryFolder")
    }
    public static var libraryFolder: URL {
        get { d.string(forKey: "libraryFolder").map { URL(fileURLWithPath: $0, isDirectory: true) } ?? Paths.defaultLibrary }
        set { d.set(newValue.path, forKey: "libraryFolder") }
    }
    public static var cookiesFile: URL? {
        get { d.string(forKey: "cookiesFile").flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } }
        set { d.set(newValue?.path, forKey: "cookiesFile") }
    }
    /// Downloads at once. Searches at up to 12 at once hit no rate limits in
    /// testing; a 429 takes it down one at a time (see Backoff).
    public static var concurrency: Int { 6 }
    /// Opus-only sources become AIFF: rekordbox plays it, and decoding to
    /// uncompressed audio adds no second round of lossy compression.
    public static var opusFallback: OpusFallback { .aiff }
    /// Check the artist's SoundCloud for a better-sounding upload before
    /// using spotDL's YouTube Music match.
    public static var preferBestQuality: Bool {
        get { d.object(forKey: "preferBestQuality") as? Bool ?? true }
        set { d.set(newValue, forKey: "preferBestQuality") }
    }
    /// Seconds between files in an Upgrades scan. Fixed (no longer a setting).
    public static var scanPause: Double { 0.5 }
    /// Seconds within which two same-name tracks count as the same recording.
    public static var durationTolerance: Double {
        get { let v = d.double(forKey: "durationTolerance"); return v == 0 ? 10 : v }
        set { d.set(max(1, newValue), forKey: "durationTolerance") }
    }
}
