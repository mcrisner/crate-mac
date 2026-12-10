import Foundation

/// Recognizes "slow down" answers from Spotify, YouTube and SoundCloud.
public enum RateLimit {
    // A bare 429 also turns up in IDs and progress, so it needs context.
    // "Sign in to confirm your age" is not a bot check.
    private static let re = try! NSRegularExpression(pattern: [
        #"http(?: error|/\S+)?:? 429\b"#, #"status(?: ?code)?['": =]+429\b"#, #"\b429:? (?:client error|too many)"#, #"error code:? 429\b"#,
        #"too many requests"#, #"rate[- ]?limit(?:ed|ing)?\b"#,
        #"confirm you.?.?re not a bot"#, #"not a (?:bot|robot)\b"#, #"captcha"#, #"unusual traffic"#,
    ].joined(separator: "|"), options: .caseInsensitive)
    private static let afterRE = try! NSRegularExpression(pattern: #"retry[- ]after[^0-9\n]{0,12}(\d+)"#, options: .caseInsensitive)

    public static func matches(_ text: String) -> Bool {
        re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    public static func retryAfter(_ text: String) -> Int? {
        guard let m = afterRE.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let r = Range(m.range(at: 1), in: text) else { return nil }
        return Int(text[r])
    }

    static func error(in text: String) -> ResolveError? {
        matches(text) ? .rateLimited(retryAfter: retryAfter(text), output: text) : nil
    }

    /// The rate limit behind an error, if that's what it is.
    public static func from(_ error: Error) -> ResolveError? {
        if let e = error as? ResolveError, case .rateLimited = e { return e }
        if let p = error as? ProcessError { return Self.error(in: p.result.combined) }
        return Self.error(in: error.localizedDescription)
    }
}

/// Slows Crate down when a service pushes back, then speeds up again.
public struct Backoff: Sendable, Equatable {
    public private(set) var hits = 0
    public private(set) var limit: Int?
    private var good = 0

    public init() {}

    /// Seconds to wait: what the service asked for, or 30 s doubling to 15 min.
    /// One fewer download at once per hit, down to one.
    public mutating func hit(retryAfter: Int?, limit full: Int) -> Double {
        hits += 1
        good = 0
        limit = max(1, (limit ?? full) - 1)
        let own = min(900, 30 * pow(2, Double(min(hits, 6) - 1)))
        return max(own, Double(retryAfter ?? 0))
    }

    /// After five good ones, one step back toward normal.
    public mutating func ok(limit full: Int) {
        guard hits > 0 else { return }
        good += 1
        guard good >= 5 else { return }
        good = 0
        hits -= 1
        limit = min(full, (limit ?? full) + 1)
        if hits == 0 { limit = nil }
    }

    public func allowed(_ full: Int) -> Int { min(full, limit ?? full) }
}
