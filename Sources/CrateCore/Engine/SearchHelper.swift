import Foundation
import Darwin

/// Keeps a search script running between searches, so only the first one
/// pays for starting Python and opening a session. Requests run one at a
/// time; a cancelled request that hasn't been sent is skipped. The script
/// exits by itself when Crate quits (its input closes).
public actor SearchHelper {
    public static let spotify = SearchHelper(Paths.spotifyScript, SpotifySearch.source)
    public static let soundcloud = SearchHelper(Paths.soundcloudScript, SoundCloudSearch.source)

    private final class Child: @unchecked Sendable {
        let process = Process()
        let input: FileHandle
        init(_ i: FileHandle) { input = i }
    }

    private let script: URL
    private let source: String
    private let executable: URL
    private let timeout: Double
    private var child: Child?
    private var waiting: (id: Int, reply: CheckedContinuation<Data, Error>)?
    private var nextID = 0
    private var busy = false
    private var queue: [CheckedContinuation<Void, Never>] = []
    private var lastUsed = Date.distantPast

    init(_ script: URL, _ source: String, executable: URL = Paths.python, timeout: Double = 25) {
        self.script = script
        self.source = source
        self.executable = executable
        self.timeout = timeout
    }

    public func call(_ args: [String]) async throws -> [String: Any] {
        let data = try await raw(args)
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ResolveError.engine("The search gave no readable answer") }
        return j
    }

    /// Opens the session ahead of the first search.
    public func warm() async { _ = try? await raw(["warm"]) }

    public func stop() {
        if let c = child { close(c) }
    }

    private func raw(_ args: [String]) async throws -> Data {
        if busy { await withCheckedContinuation { queue.append($0) } } else { busy = true }
        defer { if queue.isEmpty { busy = false } else { queue.removeFirst().resume() } }
        try Task.checkCancellation()
        // Sessions go stale; start over after a long pause.
        if child != nil, Date().timeIntervalSince(lastUsed) > 1200 { stop() }
        let reused = child != nil
        do { return try await send(args) } catch {
            if let c = child { close(c) }
            guard reused, !(error is CancellationError) else { throw error }
            return try await send(args)
        }
    }

    private func send(_ args: [String]) async throws -> Data {
        let c = try child ?? launch()
        nextID += 1
        let id = nextID
        let line = try JSONSerialization.data(withJSONObject: ["id": id, "args": args]) + Data("\n".utf8)
        let timer = Task { [timeout] in
            try await Task.sleep(for: .seconds(timeout))
            self.timedOut(id, c)
        }
        defer { timer.cancel(); lastUsed = Date() }
        return try await withCheckedThrowingContinuation { k in
            waiting = (id, k)
            do { try c.input.write(contentsOf: line) } catch { finish(id, .failure(error)) }
        }
    }

    private func launch() throws -> Child {
        // Keep the script on disk in step with this build.
        if (try? String(contentsOf: script, encoding: .utf8)) != source {
            try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
            try source.write(to: script, atomically: true, encoding: .utf8)
        }
        let i = Pipe(), o = Pipe()
        let c = Child(i.fileHandleForWriting)
        // A dead script must be an error, not a SIGPIPE that kills Crate.
        _ = fcntl(i.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        c.process.executableURL = executable
        c.process.arguments = ["-I", script.path, "serve"]
        c.process.environment = ProcessRunner.baseEnvironment
        c.process.standardInput = i
        c.process.standardOutput = o
        c.process.standardError = FileHandle.nullDevice
        try c.process.run()
        child = c
        let handle = o.fileHandleForReading
        // Not `handle.bytes`: those reads share one thread, so two helpers
        // would block each other.
        let (lines, out) = AsyncStream<String>.makeStream()
        let buffer = LockedBox(Data())
        handle.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; out.finish(); return }
            var b = buffer.value
            b.append(d)
            while let i = b.firstIndex(of: 0x0A) {
                out.yield(String(decoding: b[b.startIndex..<i], as: UTF8.self))
                b = Data(b[b.index(after: i)...])
            }
            buffer.value = b
        }
        Task { [weak self] in
            for await l in lines { await self?.received(l) }
            await self?.ended(c)
        }
        return c
    }

    private func received(_ line: String) {
        guard line.hasPrefix("CRATE "),
              let j = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(6).utf8)) as? [String: Any], let id = j["id"] as? Int else { return }
        if let out = j["out"], let d = try? JSONSerialization.data(withJSONObject: out) {
            finish(id, .success(d))
        } else {
            finish(id, .failure(ResolveError.engine((j["error"] as? String) ?? "Search failed")))
        }
    }

    private func finish(_ id: Int, _ r: Result<Data, Error>) {
        guard let w = waiting, w.id == id else { return }
        waiting = nil
        w.reply.resume(with: r)
    }

    private func timedOut(_ id: Int, _ c: Child) {
        guard waiting?.id == id else { return }
        close(c)
    }

    private func ended(_ c: Child) {
        if child === c { close(c) }
    }

    private func close(_ c: Child) {
        if child === c { child = nil }
        try? c.input.close()
        if c.process.isRunning { c.process.terminate() }
        if let w = waiting { waiting = nil; w.reply.resume(throwing: ResolveError.engine("The search stopped responding. Try again.")) }
    }
}
