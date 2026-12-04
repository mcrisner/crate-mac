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

    /// A pasted set: its tracks in order, and how many SoundCloud says it has.
    public static func set(at url: String) async throws -> (tracks: [TrackMetadata], total: Int) {
        let j: [String: Any]
        do { j = try await SearchHelper.soundcloud.call(["seturl", url]) } catch is CancellationError { throw CancellationError() } catch {
            if let rl = RateLimit.from(error) { throw rl }
            throw ResolveError.engine("Couldn't read this SoundCloud set. \(error.localizedDescription)")
        }
        let title = (j["title"] as? String) ?? "SoundCloud set"
        let t = (j["tracks"] as? [[String: Any]] ?? []).compactMap(track).map { var m = $0; m.listName = title; return m }
        return (t, max((j["total"] as? Int) ?? t.count, t.count))
    }

    public static func warm() async { await SearchHelper.soundcloud.warm() }

    static func run(_ args: [String]) async throws -> [String: Any] {
        do { return try await SearchHelper.soundcloud.call(args) } catch is CancellationError { throw CancellationError() } catch {
            throw ResolveError.engine("SoundCloud search didn't work: \(error.localizedDescription)")
        }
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

    static let source = #"""
import sys, json, itertools
from concurrent.futures import ThreadPoolExecutor
import soundcloud

_sc = None

def client():
    global _sc
    if _sc is None:
        _sc = soundcloud.SoundCloud()
    return _sc

def first(method, q, n):
    return list(itertools.islice(getattr(client(), method)(q, limit=n), n))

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
        for t in client().get_tracks(missing[i:i + 50]):
            got[t.id] = t
    return [got.get(t.id, t) for t in items if getattr(got.get(t.id, t), "title", None)]

def handle(cmd, arg=""):
    client()
    if cmd == "warm":
        return {}
    if cmd == "search":
        with ThreadPoolExecutor(4) as ex:
            t = ex.submit(first, "search_tracks", arg, 20)
            a = ex.submit(first, "search_albums", arg, 8)
            p = ex.submit(first, "search_playlists", arg, 6)
            u = ex.submit(first, "search_users", arg, 4)
        sets = []
        for x in a.result() + p.result():
            if x.id not in [y["id"] for y in sets]:
                sets.append(pl(x))
        return {"tracks": [track(x) for x in t.result()], "sets": sets,
                "users": [{"id": x.id, "username": x.username, "permalink_url": x.permalink_url, "track_count": x.track_count,
                           "followers": x.followers_count, "avatar_url": x.avatar_url} for x in u.result()]}
    if cmd == "set":
        return {"tracks": [track(t) for t in full_tracks(client().get_playlist(int(arg)).tracks)]}
    if cmd == "seturl":
        p = client().resolve(arg)
        if p is None or not hasattr(p, "tracks"):
            raise ValueError("SoundCloud didn't recognise this set")
        return {"title": p.title, "total": p.track_count, "tracks": [track(t) for t in full_tracks(p.tracks)]}
    if cmd == "user":
        return {"tracks": [track(t) for t in itertools.islice(client().get_user_tracks(int(arg), limit=50), 100)]}
    raise ValueError(cmd)

if __name__ == "__main__":
    for line in sys.stdin:
        q = json.loads(line)
        try:
            r = {"id": q["id"], "out": handle(*q["args"])}
        except Exception as e:
            r = {"id": q["id"], "error": repr(e)[:200]}
        print("CRATE " + json.dumps(r, default=str), flush=True)
"""#
}
