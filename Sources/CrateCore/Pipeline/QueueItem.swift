import Foundation
import Observation

public enum Stage: String, Codable, Sendable {
    case queued, resolving, checkingLibrary, downloading, tagging, verifying, ready
    case alreadyInLibrary, needsDecision, needsAttention, cancelled

    public var label: String {
        switch self {
        case .queued: "Queued"
        case .resolving: "Resolving"
        case .checkingLibrary: "Checking library"
        case .downloading: "Downloading"
        case .tagging: "Tagging"
        case .verifying: "Verifying"
        case .ready: "Ready"
        case .alreadyInLibrary: "Already in library"
        case .needsDecision: "Needs your choice"
        case .needsAttention: "Needs attention"
        case .cancelled: "Cancelled"
        }
    }

    public var isActive: Bool { [.resolving, .checkingLibrary, .downloading, .tagging, .verifying].contains(self) }
    public var isTerminal: Bool { [.ready, .alreadyInLibrary, .cancelled].contains(self) }
}

public enum PendingDecision: Sendable {
    /// Same artist + title in the library, but a different length.
    case differentLength(existing: [IndexedFile])
    /// The download finished but failed a check (length off, etc.).
    case verification(issue: String, staged: URL)
    /// Same audio as a library file, but the new copy is clearly better.
    case betterVersion(existing: IndexedFile, staged: URL, newBadge: String)
    /// No good automatic match: pick a candidate or paste a link.
    case pickCandidate([Candidate])
}

@MainActor
@Observable
public final class QueueItem: Identifiable {
    public let id = UUID()
    public let link: DetectedLink
    public let addedAt = Date()

    public internal(set) var stage: Stage = .queued
    public internal(set) var metadata: TrackMetadata?
    public internal(set) var probe: AudioProbe?
    public internal(set) var progress: Double?
    public internal(set) var flags: [String] = []
    public internal(set) var message: String?
    public internal(set) var decision: PendingDecision?
    public internal(set) var existingFile: IndexedFile?
    public internal(set) var finalPath: URL?
    public internal(set) var paused = false
    /// You kept this download although a check failed.
    public internal(set) var keptDespiteCheck = false
    /// Furthest failure-handling step reached (Phase 3 fills in steps 2–6).
    public internal(set) var failureStep: Int?
    public internal(set) var log: [String] = []
    /// Other sources found for this track (YouTube, SoundCloud, song.link).
    public internal(set) var candidates: [Candidate]?
    public internal(set) var searchingSources = false
    /// Where the audio actually came from: "YouTube Music", "SoundCloud AAC 160"…
    public internal(set) var downloadedFrom: String?

    var handle: ProcessHandle?
    var task: Task<Void, Never>?
    var skipDedupe = false
    var fingerprint: [UInt32]?
    /// Audio URL to download instead of the engine's own match (a picked
    /// candidate or a pasted override). Metadata still comes from the link.
    public internal(set) var overrideURL: String?
    /// Album/playlist this track belongs to, and its position in it.
    public internal(set) var batchID: UUID?
    public internal(set) var position: Int?
    /// Earlier item in the same batch that is the same track.
    public internal(set) var sameAs: UUID?

    init(link: DetectedLink) { self.link = link }

    /// What the link points to, from the paste field's quick lookup.
    public internal(set) var preview: LinkPreview?

    public var title: String { metadata?.taggedTitle ?? preview?.title ?? link.url.absoluteString }
    public var subtitle: String {
        metadata?.displayArtist ?? preview.map { [$0.subtitle, $0.detail].compactMap { $0 }.joined(separator: " · ") } ?? link.source.label
    }
    public var artworkURL: URL? { metadata?.artworkURL ?? preview?.artworkURL }

    func append(_ line: String) {
        let stamp = Self.time.string(from: Date())
        // Progress bars repaint constantly; keep only the latest one.
        if let last = log.last, Downloaders.percent(in: line) != nil, Downloaders.percent(in: last) != nil,
           last.dropFirst(9).prefix(12) == line.prefix(12) {
            log[log.count - 1] = "\(stamp) \(line)"
        } else {
            log.append("\(stamp) \(line)")
        }
        if log.count > 3000 { log.removeFirst(log.count - 3000) }
    }

    static let time: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()

    public var diagnostics: String {
        var s = "Crate diagnostics\n"
        s += "Link: \(link.url.absoluteString) (\(link.source.label) \(link.kind.rawValue))\n"
        s += "Stage: \(stage.label)\(paused ? " (paused)" : "")\n"
        if let step = failureStep { s += "Failure-handling step reached: \(step)\n" }
        if let m = metadata {
            s += "Metadata: \(m.displayArtist) – \(m.taggedTitle) | album \(m.album ?? "-") | ISRC \(m.isrc ?? "-") | \(m.duration.map { String(format: "%.1f s", $0) } ?? "-")\n"
        }
        if let p = probe { s += "Audio: \(p.badge), \(String(format: "%.1f s", p.duration))\n" }
        if let e = existingFile { s += "Existing file: \(e.path)\n" }
        if let f = finalPath { s += "File: \(f.path)\n" }
        if !flags.isEmpty { s += "Flags: \(flags.joined(separator: "; "))\n" }
        if let msg = message { s += "Message: \(msg)\n" }
        s += "Engines: \(Dependencies.enginePins.joined(separator: ", "))\n"
        s += "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n\n--- Log ---\n"
        s += log.joined(separator: "\n")
        return s
    }
}

@MainActor
@Observable
public final class Batch: Identifiable {
    public let id = UUID()
    public let link: DetectedLink
    public let title: String
    public internal(set) var playlistName: String
    /// Only some tracks of the album or set were picked.
    let isSelection: Bool
    public internal(set) var itemIDs: [UUID]
    public internal(set) var summary: String?
    public internal(set) var notes: [String] = []
    public internal(set) var xmlWritten = false
    var notified = false

    init(link: DetectedLink, title: String, itemIDs: [UUID], isSelection: Bool = false) {
        self.link = link
        self.title = title
        self.itemIDs = itemIDs
        self.playlistName = title
        self.isSelection = isSelection
    }
}

public struct HistoryEntry: Codable, Identifiable, Sendable {
    public var id: UUID
    public var date: Date
    public var title: String
    public var artist: String
    public var source: SourceKind
    public var sourceURL: String
    public var stage: Stage
    public var quality: String?
    public var path: String?
    /// Where the audio came from. Empty for entries before 0.1.2.
    public var downloadedFrom: String?
}
