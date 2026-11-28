import Foundation
import Darwin

public struct ProcessResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public var succeeded: Bool { exitCode == 0 }
    public var combined: String { stdout + (stderr.isEmpty ? "" : "\n" + stderr) }
}

public struct ProcessError: LocalizedError, Sendable {
    public let command: String
    public let result: ProcessResult
    public var errorDescription: String? {
        let tail = result.combined.split(separator: "\n").suffix(6).joined(separator: "\n")
        return "\(command) exited with \(result.exitCode)\n\(tail)"
    }
}

/// Handle to a running child process, used for per-item pause/resume/cancel.
/// Signals go to the whole process tree so ffmpeg/yt-dlp children stop too.
public final class ProcessHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var pid: pid_t = 0
    private var cancelled = false

    public init() {}

    func attach(_ p: pid_t) {
        lock.lock(); pid = p; let c = cancelled; lock.unlock()
        if c { Self.signalTree(p, SIGTERM) }
    }

    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    public func pause() { send(SIGSTOP) }
    public func resume() { send(SIGCONT) }
    public func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
        send(SIGCONT)
        send(SIGTERM)
    }

    private func send(_ sig: Int32) {
        lock.lock(); let p = pid; lock.unlock()
        if p > 0 { Self.signalTree(p, sig) }
    }

    static func signalTree(_ pid: pid_t, _ sig: Int32) {
        // Children first, so a stopped parent can't respawn them.
        var buf = [pid_t](repeating: 0, count: 256)
        let n = proc_listchildpids(pid, &buf, Int32(buf.count * MemoryLayout<pid_t>.size))
        if n > 0 {
            for child in buf.prefix(Int(n)) where child > 0 { signalTree(child, sig) }
        }
        kill(pid, sig)
    }
}

/// Collects bytes from a pipe and emits complete lines. Treats `\r` as a line
/// break too, because CLI progress bars redraw with carriage returns.
private final class LineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()
    private var all = Data()
    private let onLine: (String) -> Void

    init(onLine: @escaping (String) -> Void) { self.onLine = onLine }

    func append(_ data: Data) {
        lock.lock()
        all.append(data)
        pending.append(data)
        var lines: [String] = []
        while let idx = pending.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let lineData = pending[pending.startIndex..<idx]
            pending.removeSubrange(pending.startIndex...idx)
            if let s = String(data: lineData, encoding: .utf8), !s.trimmingCharacters(in: .whitespaces).isEmpty {
                lines.append(s)
            }
        }
        lock.unlock()
        lines.forEach(onLine)
    }

    func finish() -> String {
        lock.lock()
        let rest = pending
        pending.removeAll()
        let text = String(decoding: all, as: UTF8.self)
        lock.unlock()
        if let s = String(data: rest, encoding: .utf8), !s.trimmingCharacters(in: .whitespaces).isEmpty { onLine(s) }
        return text
    }
}

public enum ProcessRunner {
    public static var baseEnvironment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = Paths.childPATH
        env["PYTHONUNBUFFERED"] = "1"
        env["PYTHONIOENCODING"] = "utf-8"
        env["LANG"] = "en_US.UTF-8"
        env["LC_ALL"] = "en_US.UTF-8"
        env["NO_COLOR"] = "1"
        env["TERM"] = "dumb"
        // Keep spotDL's own config/cache in Crate's folder, not ~/.spotdl.
        env["SPOTDL_HOME"] = Paths.appSupport.appendingPathComponent("spotdl").path
        return env
    }

    /// Runs a command without blocking the caller's thread, streaming each
    /// output line to `onLine` (second argument is true for stderr).
    @discardableResult
    public static func run(
        _ executable: String,
        _ arguments: [String],
        cwd: URL? = nil,
        extraEnv: [String: String] = [:],
        stdin: Data? = nil,
        handle: ProcessHandle? = nil,
        onLine: (@Sendable (String, Bool) -> Void)? = nil
    ) async throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let cwd { process.currentDirectoryURL = cwd }
        process.environment = baseEnvironment.merging(extraEnv) { _, new in new }
        let inPipe: Pipe? = stdin == nil ? nil : Pipe()
        if let inPipe { process.standardInput = inPipe } else { process.standardInput = FileHandle.nullDevice }

        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        let outBuf = LineBuffer { onLine?($0, false) }
        let errBuf = LineBuffer { onLine?($0, true) }

        outPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if !d.isEmpty { outBuf.append(d) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if !d.isEmpty { errBuf.append(d) }
        }

        let h = handle ?? ProcessHandle()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<ProcessResult, Error>) in
                process.terminationHandler = { p in
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    let restOut = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let restErr = errPipe.fileHandleForReading.readDataToEndOfFile()
                    if !restOut.isEmpty { outBuf.append(restOut) }
                    if !restErr.isEmpty { errBuf.append(restErr) }
                    let r = ProcessResult(exitCode: p.terminationStatus, stdout: outBuf.finish(), stderr: errBuf.finish())
                    if h.isCancelled { cont.resume(throwing: CancellationError()) } else { cont.resume(returning: r) }
                }
                do {
                    try process.run()
                    h.attach(process.processIdentifier)
                    if let inPipe, let stdin {
                        DispatchQueue.global().async {
                            try? inPipe.fileHandleForWriting.write(contentsOf: stdin)
                            try? inPipe.fileHandleForWriting.close()
                        }
                    }
                } catch {
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    cont.resume(throwing: error)
                }
            }
        } onCancel: {
            h.cancel()
        }
    }

    /// Like `run`, but throws `ProcessError` on a non-zero exit.
    @discardableResult
    public static func runChecked(
        _ executable: String,
        _ arguments: [String],
        cwd: URL? = nil,
        extraEnv: [String: String] = [:],
        stdin: Data? = nil,
        handle: ProcessHandle? = nil,
        onLine: (@Sendable (String, Bool) -> Void)? = nil
    ) async throws -> ProcessResult {
        let r = try await run(executable, arguments, cwd: cwd, extraEnv: extraEnv, stdin: stdin, handle: handle, onLine: onLine)
        guard r.succeeded else {
            throw ProcessError(command: URL(fileURLWithPath: executable).lastPathComponent, result: r)
        }
        return r
    }
}
