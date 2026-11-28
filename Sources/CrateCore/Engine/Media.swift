import Foundation
import ImageIO
import UniformTypeIdentifiers
import CoreGraphics

public let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "mp4", "flac", "aif", "aiff", "wav", "ogg", "opus", "alac", "webm"]

/// What ffprobe says the file really is.
public struct AudioProbe: Codable, Hashable, Sendable {
    public var codec: String
    public var bitrate: Int?        // bits per second
    public var sampleRate: Int?
    public var bitsPerSample: Int?
    public var duration: Double
    public var transcodedFromOpus: Bool = false

    public var isLossless: Bool { ["flac", "alac", "pcm", "aiff", "wav"].contains(where: { codec.hasPrefix($0) }) }

    /// Badge text: "AAC 128", "MP3 320", "FLAC 24/48", "AIFF 16/48 · from Opus".
    public var badge: String {
        let name: String
        switch codec {
        case let c where c.hasPrefix("pcm"): name = "AIFF/WAV"
        default: name = codec.uppercased()
        }
        var s: String
        if isLossless {
            let bits = bitsPerSample.map(String.init) ?? "?"
            let rate = sampleRate.map { $0 % 1000 == 0 ? "\($0 / 1000)" : String(format: "%.1f", Double($0) / 1000) } ?? "?"
            s = "\(name) \(bits)/\(rate)"
        } else {
            s = "\(name) \(bitrate.map { "\(Int((Double($0) / 1000).rounded()))" } ?? "?")"
        }
        if transcodedFromOpus { s += " · from Opus" }
        return s
    }

    public var kbps: Int? { bitrate.map { $0 / 1000 } }
}

public enum Probe {
    public static func probe(_ url: URL) async throws -> AudioProbe {
        guard let ffprobe = Paths.tool("ffprobe") else { throw ResolveError.engine("ffprobe is not installed") }
        let r = try await ProcessRunner.runChecked(ffprobe, [
            "-v", "error", "-select_streams", "a:0",
            "-show_entries", "stream=codec_name,bit_rate,sample_rate,bits_per_raw_sample,bits_per_sample,sample_fmt:format=duration,bit_rate",
            "-of", "json", url.path,
        ])
        guard let j = try JSONSerialization.jsonObject(with: Data(r.stdout.utf8)) as? [String: Any],
              let stream = (j["streams"] as? [[String: Any]])?.first else {
            throw ResolveError.engine("ffprobe found no audio stream in \(url.lastPathComponent)")
        }
        let format = j["format"] as? [String: Any] ?? [:]
        func int(_ v: Any?) -> Int? { (v as? String).flatMap { Int($0) } ?? (v as? Int) }
        var bits = int(stream["bits_per_raw_sample"]) ?? int(stream["bits_per_sample"])
        if bits == 0 { bits = nil }
        return AudioProbe(
            codec: (stream["codec_name"] as? String) ?? "unknown",
            bitrate: int(stream["bit_rate"]) ?? int(format["bit_rate"]),
            sampleRate: int(stream["sample_rate"]),
            bitsPerSample: bits,
            duration: (format["duration"] as? String).flatMap(Double.init) ?? 0
        )
    }
}

public enum Transcode {
    /// rekordbox can't play Opus/Vorbis. AIFF keeps it at one lossy
    /// generation; M4A is an opt-in second generation.
    public static func fromOpus(_ src: URL, to format: OpusFallback, handle: ProcessHandle?, log: @escaping @Sendable (String) -> Void) async throws -> URL {
        guard let ffmpeg = Paths.tool("ffmpeg") else { throw ResolveError.engine("ffmpeg is not installed") }
        let ext = format == .aiff ? "aiff" : "m4a"
        let dst = src.deletingPathExtension().appendingPathExtension(ext)
        let codec = format == .aiff ? ["-c:a", "pcm_s16be"] : ["-c:a", "aac", "-b:a", "256k"]
        try await ProcessRunner.runChecked(ffmpeg, ["-nostdin", "-hide_banner", "-loglevel", "error", "-y", "-i", src.path, "-map", "0:a:0", "-map_metadata", "-1"] + codec + [dst.path], handle: handle) { l, _ in log(l) }
        try? FileManager.default.removeItem(at: src)
        return dst
    }
}

public enum Artwork {
    /// Spotify's CDN serves the original upload with this size code.
    static func largestSpotify(_ url: URL) -> URL {
        let s = url.absoluteString
        for small in ["ab67616d0000b273", "ab67616d00001e02", "ab67616d00004851"] where s.contains(small) {
            return URL(string: s.replacingOccurrences(of: small, with: "ab67616d000082c1")) ?? url
        }
        return url
    }

    static func largestSoundCloud(_ url: URL) -> URL {
        let s = url.absoluteString
        if let r = s.range(of: #"-(large|t\d+x\d+|crop|t500x500)\."#, options: .regularExpression) {
            return URL(string: s.replacingCharacters(in: r, with: "-original.")) ?? url
        }
        return url
    }

    /// Downloads the best artwork and writes a JPEG at least 1000 px on its
    /// short side. Returns the file and a note if it had to be upscaled.
    public static func fetch(for meta: TrackMetadata, into dir: URL) async -> (URL?, String?) {
        guard let base = meta.artworkURL else { return (nil, "No artwork available from the source") }
        var tries: [URL] = []
        switch meta.source {
        case .spotify: tries = [largestSpotify(base), base]
        case .soundcloud: tries = [largestSoundCloud(base), base]
        default: tries = [base]
        }
        for url in tries {
            guard let (data, resp) = try? await URLSession.shared.data(from: url),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let src = CGImageSourceCreateWithData(data as CFData, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { continue }
            let short = min(img.width, img.height)
            var note: String?
            var out = img
            if short < 1000 {
                let scale = 1000.0 / Double(short)
                if let up = resize(img, scale: scale) { out = up }
                note = "Artwork was \(img.width)×\(img.height); upscaled to \(out.width)×\(out.height)"
            } else if short > 3000 {
                if let down = resize(img, scale: 3000.0 / Double(short)) { out = down }
            }
            let dst = dir.appendingPathComponent("cover.jpg")
            guard let destRef = CGImageDestinationCreateWithURL(dst as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(destRef, out, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
            if CGImageDestinationFinalize(destRef) { return (dst, note) }
        }
        return (nil, "Could not download artwork")
    }

    static func resize(_ img: CGImage, scale: Double) -> CGImage? {
        let w = Int((Double(img.width) * scale).rounded()), h = Int((Double(img.height) * scale).rounded())
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }
}

/// Tag record as read back by the mutagen helper.
public struct TagRecord: Codable, Sendable {
    public var path: String
    public var size: Int64?
    public var mtime: Double?
    public var duration: Double?
    public var bitrate: Int?
    public var sample_rate: Int?
    public var bits_per_sample: Int?
    public var codec: String?
    public var title: String?
    public var artist: String?
    public var album: String?
    public var isrc: String?
    public var comment: String?
    public var has_art: Bool?
    public var genre: String?
    public var date: String?
    public var track: String?
    public var disc: String?
    public var album_artist: String?
    public var urls: [String]?
    public var error: String?
}

public enum Tagger {
    static func ensureScript() throws { try TagScript.install() }

    /// Writes tags and returns what the file says afterwards (read-back).
    public static func write(_ meta: TrackMetadata, comment: String, artwork: URL?, to file: URL) async throws -> TagRecord {
        try ensureScript()
        var d: [String: Any] = [
            "title": meta.taggedTitle,
            "artist": meta.displayArtist,
            "comment": comment,
        ]
        d["album"] = meta.album
        d["album_artist"] = meta.albumArtist
        d["track"] = meta.trackNumber
        d["track_total"] = meta.trackTotal
        d["disc"] = meta.discNumber
        d["disc_total"] = meta.discTotal
        d["date"] = meta.date
        d["year"] = meta.year
        d["genre"] = meta.genre
        d["isrc"] = meta.isrc
        d["artwork_path"] = artwork?.path
        let json = try JSONSerialization.data(withJSONObject: d)
        let r = try await ProcessRunner.runChecked(Paths.python.path, ["-I", Paths.tagScript.path, "write", file.path], stdin: json)
        guard let line = r.stdout.split(separator: "\n").last,
              let rec = try? JSONDecoder().decode(TagRecord.self, from: Data(line.utf8)) else {
            throw ResolveError.engine("Tag read-back failed for \(file.lastPathComponent)")
        }
        return rec
    }

    /// Reads tags for many files in one Python process.
    public static func read(_ paths: [String], onRecord: (TagRecord) async -> Void) async throws {
        try ensureScript()
        guard !paths.isEmpty else { return }
        let input = Data((paths.joined(separator: "\n") + "\n").utf8)
        let r = try await ProcessRunner.runChecked(Paths.python.path, ["-I", Paths.tagScript.path, "read"], stdin: input)
        let dec = JSONDecoder()
        for line in r.stdout.split(separator: "\n") {
            if let rec = try? dec.decode(TagRecord.self, from: Data(line.utf8)) { await onRecord(rec) }
        }
    }
}
