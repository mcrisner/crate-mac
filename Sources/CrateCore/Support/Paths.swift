import Foundation

/// Every on-disk location Crate uses. Nothing here points inside the library
/// folder except `defaultLibrary`, which is only ever read from or moved into.
public enum Paths {
    public static let home = FileManager.default.homeDirectoryForCurrentUser

    public static let appSupport = home.appendingPathComponent("Library/Application Support/Crate", isDirectory: true)
    public static let envDir = appSupport.appendingPathComponent("engines", isDirectory: true)
    public static var envBin: URL { envDir.appendingPathComponent("bin", isDirectory: true) }
    public static var python: URL { envBin.appendingPathComponent("python") }
    public static var spotdl: URL { envBin.appendingPathComponent("spotdl") }
    public static var scdl: URL { envBin.appendingPathComponent("scdl") }
    public static var ytdlp: URL { envBin.appendingPathComponent("yt-dlp") }

    public static var indexDB: URL { appSupport.appendingPathComponent("library-index.sqlite") }
    public static var tagScript: URL { appSupport.appendingPathComponent("crate_tags.py") }
    public static var saveWrapper: URL { appSupport.appendingPathComponent("crate_spotdl.py") }
    public static var soundcloudScript: URL { appSupport.appendingPathComponent("crate_sc.py") }
    public static var spotifyScript: URL { appSupport.appendingPathComponent("crate_spotify.py") }
    public static var spotdlArchive: URL { appSupport.appendingPathComponent("spotdl-archive.txt") }
    public static var scdlArchive: URL { appSupport.appendingPathComponent("scdl-archive.txt") }
    public static var history: URL { appSupport.appendingPathComponent("history.json") }
    public static var logs: URL { appSupport.appendingPathComponent("logs", isDirectory: true) }

    public static let caches = home.appendingPathComponent("Library/Caches/Crate", isDirectory: true)
    public static var staging: URL { caches.appendingPathComponent("staging", isDirectory: true) }

    public static let defaultLibrary = home.appendingPathComponent("Music/crate", isDirectory: true)
    /// The default before 0.1.2. Installs that used it keep it.
    public static let legacyLibrary = home.appendingPathComponent("Music/library", isDirectory: true)
    public static let rekordboxXML = home.appendingPathComponent("Music/rekordbox-import.xml")

    /// Directories searched for Homebrew-installed tools. A GUI app does not
    /// inherit the shell PATH, so these are added explicitly.
    public static let toolDirs = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]

    public static func tool(_ name: String) -> String? {
        for dir in toolDirs {
            let p = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    public static var childPATH: String {
        ([envBin.path] + toolDirs).joined(separator: ":")
    }

    public static func ensureDirectories() {
        let fm = FileManager.default
        for d in [appSupport, staging, logs] {
            try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
    }
}
