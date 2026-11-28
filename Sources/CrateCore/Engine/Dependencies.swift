import Foundation

public enum DependencyID: String, CaseIterable, Identifiable, Sendable {
    case homebrew, uv, ffmpeg, deno, chromaprint, engines
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .homebrew: "Homebrew"
        case .uv: "uv"
        case .ffmpeg: "FFmpeg"
        case .deno: "Deno"
        case .chromaprint: "Chromaprint (fpcalc)"
        case .engines: "Download engines"
        }
    }

    public var purpose: String {
        switch self {
        case .homebrew: "Installs the command-line tools below."
        case .uv: "Builds Crate's private Python environment."
        case .ffmpeg: "Probes, converts, and remuxes audio."
        case .deno: "JavaScript runtime yt-dlp needs for YouTube."
        case .chromaprint: "Audio fingerprints for duplicate detection."
        case .engines: "spotDL, scdl, yt-dlp, and mutagen, pinned, in Crate's own environment."
        }
    }

    /// Required for Phase 1 downloads. Chromaprint is needed from Phase 3.
    public var required: Bool { self != .chromaprint }
}

public struct DependencyStatus: Identifiable, Sendable {
    public let id: DependencyID
    public let found: Bool
    public let detail: String
}

public struct InstallStep: Sendable {
    public let executable: String
    public let arguments: [String]
    public var display: String { ([URL(fileURLWithPath: executable).lastPathComponent] + arguments.map(Self.quote)).joined(separator: " ") }
    static func quote(_ s: String) -> String { s.contains(" ") || s.contains("[") ? "'\(s)'" : s }
}

public enum Dependencies {
    public static let pythonVersion = "3.14"
    /// Pinned engine versions. Bump deliberately via "Update engines".
    public static let enginePins = [
        "spotdl==4.6.0",
        "scdl==3.0.6",
        "yt-dlp[default,curl-cffi]==2026.10.26",
        "mutagen==1.47.0",
    ]

    public static func check() async -> [DependencyStatus] {
        var out: [DependencyStatus] = []
        out.append(DependencyStatus(id: .homebrew, found: Paths.tool("brew") != nil, detail: Paths.tool("brew") ?? "Not found. Install from brew.sh"))
        out.append(await toolStatus(.uv, "uv", ["--version"]))
        let ffmpeg = await toolStatus(.ffmpeg, "ffmpeg", ["-version"])
        out.append(Paths.tool("ffprobe") == nil ? DependencyStatus(id: .ffmpeg, found: false, detail: "ffprobe missing") : ffmpeg)
        out.append(await toolStatus(.deno, "deno", ["--version"]))
        out.append(await toolStatus(.chromaprint, "fpcalc", ["-version"]))
        out.append(await engineStatus())
        return out
    }

    private static func toolStatus(_ id: DependencyID, _ name: String, _ args: [String]) async -> DependencyStatus {
        guard let path = Paths.tool(name) else { return DependencyStatus(id: id, found: false, detail: "Not installed") }
        let r = try? await ProcessRunner.run(path, args)
        let first = r?.combined.split(separator: "\n").first.map(String.init) ?? path
        return DependencyStatus(id: id, found: true, detail: first)
    }

    private static func engineStatus() async -> DependencyStatus {
        guard FileManager.default.isExecutableFile(atPath: Paths.python.path) else {
            return DependencyStatus(id: .engines, found: false, detail: "Not installed")
        }
        let code = """
        import importlib.metadata as m, json
        out = {}
        for n in ("spotdl", "scdl", "yt-dlp", "mutagen"):
            try: out[n] = m.version(n)
            except Exception: out[n] = None
        print(json.dumps(out))
        """
        guard let r = try? await ProcessRunner.run(Paths.python.path, ["-c", code]), r.succeeded,
              let data = r.stdout.data(using: .utf8),
              let v = try? JSONSerialization.jsonObject(with: data) as? [String: Any?] else {
            return DependencyStatus(id: .engines, found: false, detail: "Environment is broken; reinstall")
        }
        let names = ["spotdl", "scdl", "yt-dlp", "mutagen"]
        let missing = names.filter { (v[$0] ?? nil) == nil }
        let detail = names.map { "\($0) \((v[$0] ?? nil) as? String ?? "missing")" }.joined(separator: " · ")
        return DependencyStatus(id: .engines, found: missing.isEmpty, detail: detail)
    }

    /// The exact commands Crate will run to install a dependency. Shown to the
    /// user for approval before anything runs.
    public static func installSteps(for id: DependencyID) -> [InstallStep] {
        let brew = Paths.tool("brew") ?? "/opt/homebrew/bin/brew"
        switch id {
        case .homebrew: return []
        case .uv: return [InstallStep(executable: brew, arguments: ["install", "uv"])]
        case .ffmpeg: return [InstallStep(executable: brew, arguments: ["install", "ffmpeg"])]
        case .deno: return [InstallStep(executable: brew, arguments: ["install", "deno"])]
        case .chromaprint: return [InstallStep(executable: brew, arguments: ["install", "chromaprint"])]
        case .engines:
            let uv = Paths.tool("uv") ?? "/opt/homebrew/bin/uv"
            return [
                InstallStep(executable: uv, arguments: ["venv", "--clear", "--python", pythonVersion, Paths.envDir.path]),
                InstallStep(executable: uv, arguments: ["pip", "install", "--python", Paths.python.path] + enginePins),
            ]
        }
    }

    /// Makes uv use its own managed Python, stored inside Crate's folder, so
    /// the system Python is never used or modified.
    static var uvEnv: [String: String] {
        [
            "UV_PYTHON_PREFERENCE": "only-managed",
            "UV_PYTHON_INSTALL_DIR": Paths.appSupport.appendingPathComponent("python").path,
            "UV_CACHE_DIR": Paths.caches.appendingPathComponent("uv").path,
        ]
    }

    public static func install(_ id: DependencyID, onLine: @escaping @Sendable (String) -> Void) async throws {
        try FileManager.default.createDirectory(at: Paths.appSupport, withIntermediateDirectories: true)
        for step in installSteps(for: id) {
            onLine("$ \(step.display)")
            try await ProcessRunner.runChecked(step.executable, step.arguments, extraEnv: uvEnv) { line, _ in onLine(line) }
        }
    }
}
