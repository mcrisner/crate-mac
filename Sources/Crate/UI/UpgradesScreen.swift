import SwiftUI
import AppKit
import CrateCore

struct UpgradesScreen: View {
    @Environment(QueueController.self) private var controller
    @State private var confirming: UpgradeCandidate?
    @State private var confirmingAll = false
    @State private var confirmingAuto = false
    @State private var redownload: UpgradeCandidate?

    @State private var filter = Filter.all

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", waiting = "Waiting", replaced = "Replaced", skipped = "Skipped"
        var id: String { rawValue }
        func includes(_ c: UpgradeCandidate) -> Bool {
            switch self {
            case .all: true
            case .waiting: c.status == .found || c.status == .replacing
            case .replaced: c.status == .replaced
            case .skipped: c.status == .failed
            }
        }
    }

    private var scanner: UpgradeScanner { controller.upgrades }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(16)
            if listed.isEmpty {
                TopMessage(scanner.scanning ? "Scanning…" : "No upgrades listed", symbol: "arrow.up.circle",
                           text: "Crate looks for the same recording in higher quality.")
            } else {
                FilterBar(options: Filter.allCases.map { ($0, $0.rawValue) }, selection: $filter)
                    .overlay(alignment: .trailing) {
                        if !scanner.clearable.isEmpty {
                            Button("Clear") { scanner.clear() }
                                .help("Remove replaced and skipped rows. Scan memory and ignored files are kept.")
                                .padding(.trailing, 16).padding(.bottom, 4)
                        }
                    }
                let rows = listed.filter(filter.includes)
                if rows.isEmpty {
                    TopMessage("Nothing here", symbol: "line.3.horizontal.decrease.circle", text: "")
                } else {
                    List(rows) { row($0) }.listStyle(.inset).contentMargins(.top, 0, for: .scrollContent)
                }
            }
        }
        .navigationTitle("Upgrades")
        .sheet(item: $redownload) { RedownloadSheet(candidate: $0) }
        .confirmationDialog("Replace files automatically while scanning?", isPresented: $confirmingAuto, titleVisibility: .visible) {
            Button("Turn On Auto-replace") { scanner.autoReplace = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Each upgrade the scan finds is checked (same length and same audio fingerprint as yours). If it passes, it replaces your file right away, and your old file goes to the Trash. Every replacement is listed here and logged.\n\nrekordbox: when the file type changes (MP3 to M4A), cues, loops, beat grids and play history on that track won't carry over.")
        }
        .confirmationDialog("Replace \(pendingCount) files?", isPresented: $confirmingAll, titleVisibility: .visible) {
            Button("Replace \(pendingCount) Files") { scanner.replaceAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Each file is checked first (same length and same audio fingerprint as yours). Files that pass get your tags and artwork, and the old file goes to the Trash. Files that fail a check are left alone.\n\nrekordbox: when the file type changes (MP3 to M4A), it's a new file path, so cues, loops, beat grids and play history on those tracks won't carry over.")
        }
        .confirmationDialog("Replace this file?", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), titleVisibility: .visible) {
            if let c = confirming {
                Button("Replace with \(c.pick.label)") { Task { await scanner.replace(c) } }
                Button("Cancel", role: .cancel) {}
            }
        } message: {
            if let c = confirming {
                Text("Crate checks that the new audio is the same recording, keeps your tags and artwork, and moves \(URL(fileURLWithPath: c.path).lastPathComponent) to the Trash.\n\nrekordbox: if the file type changes (for example MP3 to M4A), it's a new file path, so cues, loops, beat grids and play history on the old file won't carry over. Re-import it and redo cues.")
            }
        }
    }

    private var listed: [UpgradeCandidate] { scanner.candidates.filter { $0.status != .ignored } }

    /// Running totals: "12 found · 9 replaced · 1 skipped · 2 waiting".
    private var totals: String {
        let replaced = listed.filter { $0.status == .replaced }.count
        let failed = listed.filter { $0.status == .failed }.count
        var parts = ["\(listed.count) found"]
        if pendingCount > 0 { parts.append("\(pendingCount) waiting") }
        if replaced > 0 { parts.append("\(replaced) replaced") }
        if failed > 0 { parts.append("\(failed) skipped") }
        return parts.joined(separator: " · ")
    }

    private var pendingCount: Int { scanner.candidates.filter { $0.status == .found }.count }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { status.frame(minWidth: 240, alignment: .leading); Spacer(minLength: 8); controls }
            VStack(alignment: .leading, spacing: 10) { status; controls }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassPanel(cornerRadius: 18)
    }

    private var slowed: String? {
        scanner.waitingUntil.map { "SoundCloud asked Crate to slow down. Continues at \($0.formatted(date: .omitted, time: .shortened))." }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 4) {
            if scanner.replacingAll {
                let p = scanner.replaceAllProgress
                Text("Replacing \(min(p.done + 1, p.total)) of \(p.total)…").font(.headline).monospacedDigit()
                ProgressView(value: Double(p.done), total: Double(max(p.total, 1)))
            } else if scanner.scanning {
                Text("Scanned \(scanner.scanned) of \(scanner.total) · \(totals)").font(.headline).monospacedDigit()
                Text(slowed ?? scanner.current ?? " ").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                ProgressView(value: Double(scanner.scanned), total: Double(max(scanner.total, 1)))
            } else {
                Text(scanner.notice ?? totals).font(.headline).monospacedDigit()
                if let d = scanner.lastScan {
                    Text("Last scan \(d.formatted(date: .abbreviated, time: .shortened))")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            if scanner.replacingAll {
                Button("Stop Replacing") { scanner.stopReplaceAll() }
            } else if pendingCount > 0 {
                Button("Replace All (\(pendingCount))") { confirmingAll = true }
                    .buttonStyle(.borderedProminent)
                    .help("Replace every waiting file, with the same checks as Replace")
            }
            Toggle("Auto-replace", isOn: Binding(get: { scanner.autoReplace }, set: { on in
                if on { confirmingAuto = true } else { scanner.autoReplace = false }
            }))
            .toggleStyle(.switch).controlSize(.small)
            .help("Replace each upgrade as soon as the scan finds it, with the same checks as Replace")
            if scanner.scanning {
                Button("Stop Scan") { scanner.stop() }
            } else {
                Menu {
                    Button("Rescan Everything") { scanner.start(rescanAll: true) }
                } label: {
                    Text(scanner.canResume ? "Resume Scan" : "Scan Library")
                } primaryAction: {
                    scanner.start()
                }
                .disabled(!controller.ready)
            }
        }
        .fixedSize()
    }

    private func row(_ c: UpgradeCandidate) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(c.title).font(.body.weight(.medium)).lineLimit(1).help(c.title)
                Text(c.displayArtist).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                if c.status != .replaced, let m = c.message {
                    Text(m).font(.caption).foregroundStyle(c.status == .failed ? .red : .secondary).lineLimit(2).help(m)
                }
                if let n = c.note { Text(n).font(.caption).foregroundStyle(.orange).lineLimit(2).help(n) }
            }
            .help(c.newFileName ?? "")
            Spacer(minLength: 8)
            Pill(text: c.current, tint: .secondary)
            Image(systemName: "arrow.right").foregroundStyle(.tertiary)
            Pill(text: c.pick.label.replacingOccurrences(of: "SoundCloud ", with: ""), symbol: "cloud.fill", tint: SourceKind.soundcloud.tint)
            switch c.status {
            case .found, .failed:
                Button("Listen") { if let u = URL(string: c.pick.url) { NSWorkspace.shared.open(u) } }
                Button("Replace…") { if c.wasMismatch { redownload = c } else { confirming = c } }.buttonStyle(.borderedProminent)
                Menu {
                    Button("Reveal Current File") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: c.path)]) }
                    if c.status == .failed {
                        Button("Redownload…") { redownload = c }
                    }
                    Button("Ignore") { scanner.ignore(c) }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize()
            case .replacing:
                ProgressView().controlSize(.small)
            case .replaced:
                Pill(text: "Replaced", symbol: "checkmark", tint: .green).help(c.newFileName ?? "")
            case .ignored:
                EmptyView()
            }
        }
        .controlSize(.small)
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .contextMenu {
            if let u = c.newFileURL {
                Button("Reveal New File") { NSWorkspace.shared.activateFileViewerSelecting([u]) }
                Button("Open Trash") { NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")) }
            } else {
                Button("Reveal Current File") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: c.path)]) }
            }
        }
    }
}

/// Replace a file even though the new audio didn't match it.
struct RedownloadSheet: View {
    @Environment(QueueController.self) private var controller
    @Environment(\.dismiss) private var dismiss
    let candidate: UpgradeCandidate
    @State private var link = ""

    private var pasted: String { link.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var pastedURL: URL? {
        guard let u = URL(string: pasted), ["http", "https"].contains(u.scheme?.lowercased()), u.host != nil else { return nil }
        return u
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Redownload \(candidate.title)?").font(.title3.weight(.semibold))
            Label(candidate.message ?? "The new audio didn't pass the checks.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text("This skips the length and fingerprint match, so you may get a different recording. Crate downloads and checks the new file first, copies your tags and artwork, then moves \(URL(fileURLWithPath: candidate.path).lastPathComponent) to the Trash.")
            Text("rekordbox: cues, loops, beat grids and play history may not carry over or line up.").foregroundStyle(.secondary)
            HStack {
                Text("Source: \(pasted.isEmpty ? candidate.pick.label : "your link")").lineLimit(1)
                Spacer()
                Button("Listen") { if let u = pasted.isEmpty ? URL(string: candidate.pick.url) : pastedURL { NSWorkspace.shared.open(u) } }
                    .disabled(!pasted.isEmpty && pastedURL == nil)
            }
            TextField("Use another link instead (optional)", text: $link).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Redownload and Replace") {
                    let url = pasted.isEmpty ? nil : pastedURL?.absoluteString
                    Task { await controller.upgrades.replace(candidate, anyway: true, from: url) }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!pasted.isEmpty && pastedURL == nil)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 480)
    }
}
