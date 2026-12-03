import Foundation
import Darwin

/// Swaps one library file for a better download. The download, the swap and
/// the Trash are replaceable, so tests run on temp copies.
public struct FileReplacer: Sendable {
    var download: @Sendable (QualityScout.Pick, URL) async throws -> URL = { pick, dir in
        try await QualityScout.download(pick, into: dir, handle: nil, progress: { _ in }, log: { _ in }).file
    }
    public var trash: @Sendable (URL) throws -> URL = { url in
        var out: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &out)
        guard let u = out as URL? else { throw ResolveError.engine("macOS didn't say where it put the old file") }
        return u
    }
    var move: @Sendable (URL, URL) throws -> Void = FileReplacer.moveExclusive
    public var stagingRoot = Paths.staging

    public init() {}

    /// Rename that fails instead of overwriting.
    static func moveExclusive(_ src: URL, _ dst: URL) throws {
        if renamex_np(src.path, dst.path, UInt32(RENAME_EXCL)) == 0 { return }
        guard errno == EXDEV else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "Couldn't put the new file in the library: \(String(cString: strerror(errno)))"])
        }
        try FileManager.default.moveItem(at: src, to: dst)
    }

    public func replace(old: URL, title: String, artist: String, pick: QualityScout.Pick, matchAudio: Bool) async throws -> URL {
        let fm = FileManager.default
        let staging = stagingRoot.appendingPathComponent("upgrade-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        var file = try await download(pick, staging)
        var probe = try await Probe.probe(file)
        let oldProbe = try await Probe.probe(old)
        if ["opus", "vorbis"].contains(probe.codec) {
            guard !matchAudio else { throw ResolveError.notFound("Upgrade came as Opus; skipped") }
            file = try await Transcode.fromOpus(file, to: AppSettings.opusFallback, handle: nil, log: { _ in })
            probe = try await Probe.probe(file)
        }
        try await Self.checkPlayable(file)
        if probe.duration < 35, oldProbe.duration > 60 {
            throw ResolveError.notFound("The download is only a \(Int(probe.duration))-second preview")
        }
        if matchAudio {
            guard abs(probe.duration - oldProbe.duration) <= 3 else {
                throw ResolveError.notFound(String(format: "Lengths differ (%.0f s vs your %.0f s); not the same edit", probe.duration, oldProbe.duration))
            }
            guard Paths.tool("fpcalc") != nil else { throw ResolveError.engine("fpcalc is missing, so the audio can't be compared") }
            let sim = Fingerprint.similarity(try await Fingerprint.compute(file), try await Fingerprint.compute(old))
            guard sim >= 0.82 else { throw ResolveError.notFound(String(format: "Audio doesn't match your file (%.0f%% similar)", sim * 100)) }
        }

        // Carry over tags and artwork.
        var rec: TagRecord?
        try await Tagger.read([old.path]) { rec = $0 }
        guard let rec, rec.error == nil else { throw ResolveError.engine("Couldn't read your file's tags, so nothing was replaced") }
        var meta = TrackMetadata(title: rec.title ?? title, artists: [rec.artist ?? artist], sourceURL: pick.url, source: .soundcloud)
        meta.album = rec.album
        meta.albumArtist = rec.album_artist
        meta.genre = rec.genre
        meta.date = rec.date
        meta.isrc = rec.isrc
        meta.trackNumber = rec.track.flatMap { Int($0) }
        meta.discNumber = rec.disc.flatMap { Int($0) }
        let art = staging.appendingPathComponent("cover.jpg")
        if rec.has_art == true, let ffmpeg = Paths.tool("ffmpeg") {
            _ = try? await ProcessRunner.run(ffmpeg, ["-nostdin", "-loglevel", "error", "-y", "-i", old.path, "-an", "-frames:v", "1", art.path])
        }
        let hasArt = fm.fileExists(atPath: art.path)
        if rec.has_art == true, !hasArt { throw ResolveError.engine("Couldn't copy your file's artwork, so nothing was replaced") }
        var comment = rec.comment ?? ""
        comment += (comment.isEmpty ? "" : " | ") + "Upgraded to \(pick.label) from \(pick.url) by Crate"
        let check = try await Tagger.write(meta, comment: comment, artwork: hasArt ? art : nil, to: file)
        guard check.title == meta.taggedTitle, check.artist == meta.displayArtist else { throw ResolveError.engine("Tags didn't save on the new file, so nothing was replaced") }

        // Last chance to stop before touching the library.
        try Task.checkCancellation()
        let dst = old.deletingPathExtension().appendingPathExtension(file.pathExtension.lowercased())
        let sameName = dst.path.lowercased() == old.path.lowercased()
        if !sameName, fm.fileExists(atPath: dst.path) {
            throw ResolveError.notFound("\(dst.lastPathComponent) already exists in your library, so nothing was replaced")
        }
        let trashed = try trash(old)
        do {
            try move(file, dst)
        } catch {
            do { try Self.moveExclusive(trashed, old) } catch let restore {
                throw ResolveError.engine("The new file couldn't be added and your old file couldn't be put back. It's here: \(trashed.path) (\(restore.localizedDescription))")
            }
            throw error
        }
        return dst
    }

    /// Decodes the whole file; a broken download fails here.
    static func checkPlayable(_ file: URL) async throws {
        guard let ffmpeg = Paths.tool("ffmpeg") else { throw ResolveError.engine("ffmpeg is not installed") }
        let r = try await ProcessRunner.run(ffmpeg, ["-nostdin", "-v", "error", "-xerror", "-i", file.path, "-map", "0:a:0", "-f", "null", "-"])
        guard r.succeeded, try await Probe.probe(file).duration > 1 else {
            throw ResolveError.notFound("The download isn't playable audio")
        }
    }
}
