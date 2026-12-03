import Foundation

/// An album, playlist, or SoundCloud set shown in Search, with a way to load
/// its tracks.
public struct CollectionRef: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable { case appleAlbum, soundcloudSet, soundcloudUser, spotifyAlbum, spotifyArtist }
    public let id: String
    public let kind: Kind
    public let title: String
    public let subtitle: String
    public let year: String?
    public let trackCount: Int
    public let artworkURL: URL?
    public let url: URL
}

/// Searches SoundCloud through soundcloud-v2 (installed with scdl in Crate's
/// environment; it finds its own public client ID, no login).
public enum SoundCloudSearch {
    public struct Results: Sendable {
        public var tracks: [TrackMetadata] = []
        public var sets: [CollectionRef] = []
        public var users: [CollectionRef] = []
        public init() {}
        public var isEmpty: Bool { tracks.isEmpty && sets.isEmpty && users.isEmpty }
    }

    public static func search(_ term: String) async throws -> Results {
        let j = try await run(["search", term])
        var r = Results()
        r.tracks = (j["tracks"] as? [[String: Any]] ?? []).compactMap(track)
        r.sets = (j["sets"] as? [[String: Any]] ?? []).compactMap { set($0) }
        r.users = (j["users"] as? [[String: Any]] ?? []).compactMap(user)
        return r
    }

    /// Tracks of a set, or a user's uploads.
    public static func tracks(of ref: CollectionRef) async throws -> [TrackMetadata] {
        let j = try await run([ref.kind == .soundcloudUser ? "user" : "set", ref.id])
        return (j["tracks"] as? [[String: Any]] ?? []).compactMap(track).map { var m = $0; m.listName = ref.title; return m }
    }

    static func run(_ args: [String]) async throws -> [String: Any] {
        try Script.install()
        let r = try await ProcessRunner.run(Paths.python.path, ["-I", Paths.soundcloudScript.path] + args)
        guard r.succeeded, let line = r.stdout.split(separator: "\n").last,
              let j = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
            throw ResolveError.engine("SoundCloud search failed: " + (r.stderr.split(separator: "\n").last.map(String.init) ?? "no output"))
        }
        return j
    }

    static func art(_ s: String?) -> URL? {
        s.flatMap { URL(string: $0.replacingOccurrences(of: "-large.", with: "-t500x500.")) }
    }

    static func track(_ t: [String: Any]) -> TrackMetadata? {
        guard let url = t["permalink_url"] as? String, let title = t["title"] as? String else { return nil }
        var j: [String: Any] = [
            "title": title, "uploader": (t["user"] as? String) ?? "", "webpage_url": url,
            "duration": Double((t["duration"] as? Int) ?? 0) / 1000, "id": (t["id"] as? Int).map(String.init) ?? "",
        ]
        if let g = t["genre"] as? String { j["genre"] = g }
        if let d = t["date"] as? String, d.count >= 10 { j["upload_date"] = d.prefix(10).replacingOccurrences(of: "-", with: "") }
        var m = SoundCloudResolver.map(j, fallbackURL: url)
        m.artworkURL = art(t["artwork_url"] as? String)
        return m
    }

    static func set(_ s: [String: Any]) -> CollectionRef? {
        guard let id = s["id"] as? Int, let url = (s["permalink_url"] as? String).flatMap(URL.init(string:)) else { return nil }
        return CollectionRef(id: String(id), kind: .soundcloudSet, title: (s["title"] as? String) ?? "Set",
                             subtitle: (s["user"] as? String) ?? "", year: (s["date"] as? String).map { String($0.prefix(4)) },
                             trackCount: (s["track_count"] as? Int) ?? 0, artworkURL: art(s["artwork_url"] as? String), url: url)
    }

    static func user(_ u: [String: Any]) -> CollectionRef? {
        guard let id = u["id"] as? Int, let url = (u["permalink_url"] as? String).flatMap(URL.init(string:)) else { return nil }
        return CollectionRef(id: String(id), kind: .soundcloudUser, title: (u["username"] as? String) ?? "Artist",
                             subtitle: "\((u["followers"] as? Int) ?? 0) followers", year: nil,
                             trackCount: (u["track_count"] as? Int) ?? 0, artworkURL: art(u["avatar_url"] as? String), url: url)
    }

    enum Script {
        static let version = 1
        static func install() throws {
            let header = "# crate_sc v\(version)\n"
            if let s = try? String(contentsOf: Paths.soundcloudScript, encoding: .utf8), s.hasPrefix(header) { return }
            try (header + source).write(to: Paths.soundcloudScript, atomically: true, encoding: .utf8)
        }
        static let source = #"""
import sys, json, itertools
import soundcloud

sc = soundcloud.SoundCloud()

def art(o):
    return getattr(o, "artwork_url", None) or getattr(getattr(o, "user", None), "avatar_url", None)

def track(t):
    return {"id": t.id, "title": t.title, "user": t.user.username, "duration": t.duration,
            "permalink_url": t.permalink_url, "artwork_url": art(t), "genre": getattr(t, "genre", None),
            "date": str(getattr(t, "release_date", None) or getattr(t, "created_at", "") or "")}

def pl(p):
    return {"id": p.id, "title": p.title, "user": p.user.username, "track_count": p.track_count,
            "permalink_url": p.permalink_url, "artwork_url": art(p),
            "date": str(getattr(p, "release_date", None) or getattr(p, "created_at", "") or "")}

def full_tracks(items):
    items = list(items)
    missing = [t.id for t in items if not getattr(t, "title", None)]
    got = {}
    for i in range(0, len(missing), 50):
        for t in sc.get_tracks(missing[i:i + 50]):
            got[t.id] = t
    return [got.get(t.id, t) for t in items if getattr(got.get(t.id, t), "title", None)]

cmd = sys.argv[1]
if cmd == "search":
    q = sys.argv[2]
    out = {
        "tracks": [track(t) for t in itertools.islice(sc.search_tracks(q, limit=20), 20)],
        "sets": [pl(p) for p in itertools.islice(sc.search_albums(q, limit=8), 8)]
              + [pl(p) for p in itertools.islice(sc.search_playlists(q, limit=6), 6)],
        "users": [{"id": u.id, "username": u.username, "permalink_url": u.permalink_url,
                   "track_count": u.track_count, "followers": u.followers_count, "avatar_url": u.avatar_url}
                  for u in itertools.islice(sc.search_users(q, limit=4), 4)],
    }
elif cmd == "set":
    p = sc.get_playlist(int(sys.argv[2]))
    out = {"tracks": [track(t) for t in full_tracks(p.tracks)]}
elif cmd == "user":
    out = {"tracks": [track(t) for t in itertools.islice(sc.get_user_tracks(int(sys.argv[2]), limit=50), 100)]}
print(json.dumps(out, default=str))
"""#
    }
}
