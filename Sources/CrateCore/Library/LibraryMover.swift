import Foundation
import Darwin

public enum LibraryMover {
    /// "Artist - Title (Version)", with characters Finder and rekordbox
    /// dislike replaced, and a sane length.
    public static func baseName(for meta: TrackMetadata) -> String {
        var artist = meta.displayArtist
        if artist.count > 80 { artist = meta.artists.first ?? artist }
        return sanitize("\(artist) - \(meta.taggedTitle)")
    }

    public static func sanitize(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        var out = String(s.unicodeScalars.map { bad.contains($0) ? "-" : Character($0) })
        out = out.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        while out.hasPrefix(".") { out.removeFirst() }
        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        if out.utf8.count > 200 { out = String(out.prefix(180)).trimmingCharacters(in: .whitespaces) }
        return out.isEmpty ? "Untitled" : out
    }

    /// Moves a verified file into the library. Never overwrites: on a name
    /// collision it tries " (2)", " (3)", … The final step is an atomic
    /// rename that fails if the destination exists (RENAME_EXCL).
    public static func moveIntoLibrary(_ src: URL, meta: TrackMetadata, library: URL) throws -> URL {
        let ext = src.pathExtension.lowercased()
        let base = baseName(for: meta)
        let fm = FileManager.default
        try fm.createDirectory(at: library, withIntermediateDirectories: true)
        for n in 1...999 {
            let name = n == 1 ? "\(base).\(ext)" : "\(base) (\(n)).\(ext)"
            let dst = library.appendingPathComponent(name)
            if fm.fileExists(atPath: dst.path) { continue }
            let rc = src.path.withCString { s in dst.path.withCString { d in renamex_np(s, d, UInt32(RENAME_EXCL)) } }
            if rc == 0 { return dst }
            if errno == EEXIST { continue }
            if errno == EXDEV {
                // Different volume: copy (which refuses to overwrite), then remove staging.
                try fm.copyItem(at: src, to: dst)
                try? fm.removeItem(at: src)
                return dst
            }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "Could not move \(src.lastPathComponent) into the library: \(String(cString: strerror(errno)))"])
        }
        throw NSError(domain: "Crate", code: 1, userInfo: [NSLocalizedDescriptionKey: "Too many files named \(base)"])
    }
}
