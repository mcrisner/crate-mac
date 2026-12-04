import Foundation

/// Looks for a newer release of Crate on GitHub. Nothing is downloaded or
/// installed: the app only tells you and links to the release.
public enum UpdateCheck {
    public static let repo = "mcrisner/crate-mac"

    public struct Release: Sendable, Equatable {
        public let version: String
        public let notes: String
        public let page: URL
        public let download: URL?
    }

    public static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// The newest release, or nil when you're up to date.
    public static func newer(than current: String = currentVersion) async throws -> Release? {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 15
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return nil }   // no releases yet
        guard code == 200, let j = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = j["tag_name"] as? String, let page = (j["html_url"] as? String).flatMap(URL.init(string:)) else {
            throw ResolveError.engine("GitHub didn't answer (HTTP \(code))")
        }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard isNewer(version, than: current) else { return nil }
        let assets = j["assets"] as? [[String: Any]] ?? []
        let zip = assets.first { ($0["name"] as? String)?.hasSuffix(".zip") == true }?["browser_download_url"] as? String
        return Release(version: version, notes: (j["body"] as? String) ?? "", page: page, download: zip.flatMap(URL.init(string:)))
    }

    /// "0.1.10" is newer than "0.1.9".
    public static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }
}
