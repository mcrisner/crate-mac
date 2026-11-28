import Foundation

/// Chromaprint fingerprints via `fpcalc -raw`, compared by bit error rate
/// across small time offsets. Catches the same recording under different
/// metadata (a SoundCloud upload of a track you have from Spotify).
public enum Fingerprint {
    /// Seconds of audio fpcalc analyses (its default is 120).
    static let length = 120

    public static func compute(_ url: URL) async throws -> [UInt32] {
        guard let fpcalc = Paths.tool("fpcalc") else { throw ResolveError.engine("fpcalc (Chromaprint) is not installed") }
        let r = try await ProcessRunner.runChecked(fpcalc, ["-raw", "-json", "-length", String(length), url.path])
        guard let j = try JSONSerialization.jsonObject(with: Data(r.stdout.utf8)) as? [String: Any],
              let fp = j["fingerprint"] as? [Any] else { throw ResolveError.engine("fpcalc returned no fingerprint") }
        return fp.compactMap { ($0 as? NSNumber).map { UInt32(truncatingIfNeeded: $0.int64Value) } }
    }

    public static func encode(_ fp: [UInt32]) -> String {
        fp.withUnsafeBufferPointer { Data(buffer: $0) }.base64EncodedString()
    }

    public static func decode(_ s: String) -> [UInt32] {
        guard let d = Data(base64Encoded: s) else { return [] }
        return d.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
    }

    /// 1.0 = identical, ~0.5 = unrelated. Tries offsets up to ±maxShift
    /// frames (~0.124 s each) so a slightly different start still lines up.
    public static func similarity(_ a: [UInt32], _ b: [UInt32], maxShift: Int = 80) -> Double {
        guard a.count >= 40, b.count >= 40 else { return 0 }
        var best = 0.0
        for shift in -maxShift...maxShift {
            let aStart = max(0, shift), bStart = max(0, -shift)
            let n = min(a.count - aStart, b.count - bStart)
            guard n >= 40 else { continue }
            var bits = 0
            a.withUnsafeBufferPointer { pa in
                b.withUnsafeBufferPointer { pb in
                    for i in 0..<n { bits += (pa[aStart + i] ^ pb[bStart + i]).nonzeroBitCount }
                }
            }
            let sim = 1.0 - Double(bits) / Double(n * 32)
            if sim > best { best = sim }
        }
        return best
    }

    /// Same recording: very similar audio and nearly the same length.
    /// The length check keeps radio edits and extended mixes apart, which
    /// share their opening minutes.
    public static func isSameRecording(similarity: Double, durationA: Double?, durationB: Double?) -> Bool {
        guard similarity >= 0.82 else { return false }
        guard let a = durationA, let b = durationB, a > 0, b > 0 else { return similarity >= 0.9 }
        return abs(a - b) <= max(5, 0.03 * max(a, b))
    }
}
