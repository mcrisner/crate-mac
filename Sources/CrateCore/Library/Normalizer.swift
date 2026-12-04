import Foundation

/// One way of reading a track's name, used for metadata dedupe.
public struct NameKey: Hashable, Sendable {
    /// "base title#version1+version2". Version labels are part of the key,
    /// so a remix never matches the original.
    public let titleKey: String
    public let artists: Set<String>

    public func matches(_ other: NameKey) -> Bool {
        titleKey == other.titleKey && !artists.isDisjoint(with: other.artists)
    }
}

public enum Normalizer {
    public static let version = 2

    /// Parenthesized text that does not make a different recording.
    static let ignorableGroups: [String] = [
        #"^original( mix)?$"#, #"^remaster(ed)?( \d{4})?$"#, #"^\d{4} remaster(ed)?$"#, #"^explicit$"#, #"^clean$"#,
        #"^official( music)? (video|audio)$"#, #"^(official )?lyric(s)?( video)?$"#, #"^audio$"#, #"^hq$"#, #"^hd$"#,
        #"^free (dl|download)$"#, #"^out now$"#, #"^visuali[sz]er$"#, #"^radio$"#,
    ]

    private static let promo = #"(?:free ?dl|free ?download|out now!?|download for full mix|premiere|supported by [^\])]*|official (?:music )?video|official audio|\d+k freebie)"#

    /// Removes promo tags from an upload's title: "(FREE DL)", "[Out Now]",
    /// a trailing "Free Download". Version names are never touched.
    public static func withoutPromo(_ title: String) -> String {
        var s = title
        for (p, r) in [(#"\s*[\(\[]\s*"# + promo + #"\s*[\)\]]\s*"#, " "), (#"\s+(?:free ?dl|free ?download|official audio)\s*$"#, ""), (#"\s{2,}"#, " ")] {
            s = s.replacingOccurrences(of: p, with: r, options: [.regularExpression, .caseInsensitive])
        }
        s = s.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? title : s
    }

    /// Lowercase, strip accents and width variants.
    public static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US"))
    }

    /// Letters and digits only, single spaces.
    static func squash(_ s: String) -> String {
        let mapped = fold(s).unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(mapped).split(separator: " ").joined(separator: " ")
    }

    static let artistSplit = try! NSRegularExpression(
        pattern: #"\s*(?:,|&|\+|/|;|\bfeat\.?(?=\s)|\bft\.?(?=\s)|\bfeaturing\b|\bwith\b|\s+x\s+|\s+and\s+|\bvs\.?(?=\s))\s*"#,
        options: [.caseInsensitive])

    public static func artistTokens(_ artists: [String]) -> Set<String> {
        var out = Set<String>()
        for a in artists {
            let ns = a as NSString
            var last = 0
            var pieces: [String] = []
            for m in artistSplit.matches(in: a, range: NSRange(location: 0, length: ns.length)) {
                pieces.append(ns.substring(with: NSRange(location: last, length: m.range.location - last)))
                last = m.range.location + m.range.length
            }
            pieces.append(ns.substring(from: last))
            for p in pieces {
                let k = squash(p)
                if !k.isEmpty { out.insert(k) }
            }
        }
        return out
    }

    static let featInTitle = try! NSRegularExpression(
        pattern: #"[\(\[]\s*(?:feat\.?|ft\.?|featuring|with)\s+([^\)\]]+)[\)\]]|\s(?:feat\.?|ft\.?|featuring)\s+([^\(\[]+)"#,
        options: [.caseInsensitive])

    static let groupRE = try! NSRegularExpression(pattern: #"[\(\[\{]([^\)\]\}]*)[\)\]\}]"#)

    /// Splits a title into base + version labels, and pulls out featured
    /// artists. Returns (titleKey, featuredArtists).
    static func titleKey(_ title: String) -> (String, [String]) {
        var t = title
        var featured: [String] = []
        let ns = t as NSString
        for m in featInTitle.matches(in: t, range: NSRange(location: 0, length: ns.length)).reversed() {
            for g in 1...2 where m.range(at: g).location != NSNotFound {
                featured.append(ns.substring(with: m.range(at: g)))
            }
            t = (t as NSString).replacingCharacters(in: m.range, with: " ")
        }
        var versions: [String] = []
        let ns2 = t as NSString
        for m in groupRE.matches(in: t, range: NSRange(location: 0, length: ns2.length)) {
            let inner = squash(ns2.substring(with: m.range(at: 1)))
            guard !inner.isEmpty else { continue }
            if ignorableGroups.contains(where: { inner.range(of: $0, options: .regularExpression) != nil }) { continue }
            versions.append(inner)
        }
        let base = squash(groupRE.stringByReplacingMatches(in: t, range: NSRange(location: 0, length: ns2.length), withTemplate: " "))
        return (base + "#" + versions.sorted().joined(separator: "+"), featured)
    }

    /// All plausible readings of a (title, artists) pair.
    /// - `trustArtists`: true for platform metadata (Spotify, Apple Music),
    ///   false for files and SoundCloud uploads, where the title often reads
    ///   "Artist - Title" and the artist field is the uploader.
    public static func keys(title: String, artists: [String], trustArtists: Bool) -> [NameKey] {
        var out: [NameKey] = []
        func add(_ title: String, _ artists: [String]) {
            let (k, feat) = titleKey(title)
            let a = artistTokens(artists + feat)
            guard !k.hasPrefix("#"), !a.isEmpty else { return }
            out.append(NameKey(titleKey: k, artists: a))
        }
        add(title, artists)
        if let r = title.range(of: " - ") {
            let left = String(title[..<r.lowerBound]), right = String(title[r.upperBound...])
            // "Song - Extended Mix" (Spotify) → "Song (Extended Mix)"
            add("\(left) (\(right))", artists)
            // "Artist - Song" (SoundCloud, hand-named files)
            if !trustArtists { add(right, [left] + artists) }
        }
        return Array(Set(out))
    }
}
