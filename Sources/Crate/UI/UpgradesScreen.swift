import SwiftUI
import AppKit
import CrateCore

struct UpgradesScreen: View {
    @Environment(QueueController.self) private var controller
    @State private var confirming: UpgradeCandidate?
    @State private var confirmingAll = false
    @State private var confirmingAuto = false
    @State private var autoReplace = false

    private var scanner: UpgradeScanner { controller.upgrades }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(16)
            Divider()
            if scanner.candidates.isEmpty {
                ContentUnavailableView(scanner.scanning ? "Scanning…" : "No upgrades found yet",
                                       systemImage: "arrow.up.circle",
                                       description: Text("Crate checks each lossy file under 256 kbps for the same recording on the artist's SoundCloud at clearly higher quality. Nothing is replaced unless you choose to."))
                    .frame(maxHeight: .infinity)
            } else {
                List {
                    ForEach(scanner.candidates.filter { $0.status != .ignored }) { c in
                        row(c)
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("Upgrades")
        .onAppear { autoReplace = scanner.autoReplace }
        .confirmationDialog("Replace files automatically while scanning?", isPresented: $confirmingAuto, titleVisibility: .visible) {
            Button("Turn On Auto-replace") { autoReplace = true; scanner.autoReplace = true }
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
        if replaced > 0 { parts.append("\(replaced) replaced") }
        if failed > 0 { parts.append("\(failed) skipped") }
        if pendingCount > 0 { parts.append("\(pendingCount) waiting") }
        return parts.joined(separator: " · ")
    }

    private var pendingCount: Int { scanner.candidates.filter { $0.status == .found }.count }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                if scanner.replacingAll {
                    Text("Replacing \(scanner.replaceAllProgress.done + 1 > scanner.replaceAllProgress.total ? scanner.replaceAllProgress.total : scanner.replaceAllProgress.done + 1) of \(scanner.replaceAllProgress.total)…")
                        .font(.headline).monospacedDigit()
                    ProgressView(value: Double(scanner.replaceAllProgress.done), total: Double(max(scanner.replaceAllProgress.total, 1)))
                } else if let summary = scanner.replaceAllSummary, !scanner.scanning {
                    Text(summary).font(.headline)
                    Text("Replaced files' originals are in the Trash. In rekordbox, re-import the library folder to pick up the new files.")
                        .font(.callout).foregroundStyle(.secondary)
                } else if scanner.scanning {
                    Text("Scanned \(scanner.scanned) of \(scanner.total) · \(totals)")
                        .font(.headline).monospacedDigit()
                    if let cur = scanner.current { Text(cur).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                    ProgressView(value: Double(scanner.scanned), total: Double(max(scanner.total, 1)))
                } else {
                    Text(listed.isEmpty ? "Find better versions of tracks you have" : totals)
                        .font(.headline)
                    Text(scanner.lastScan.map { "Last scan \($0.formatted(date: .abbreviated, time: .shortened)). One file every 2 s so SoundCloud doesn't rate-limit; a full scan of ~500 files takes about 30 minutes and picks up where it stopped." }
                         ?? "Checks one file every 2 s so SoundCloud doesn't rate-limit. A full scan of ~500 files takes about 30 minutes and can be stopped and resumed.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if scanner.replacingAll {
                Button("Stop Replacing") { scanner.stopReplaceAll() }
            } else if pendingCount > 0 {
                Button { confirmingAll = true } label: {
                    Label("Replace All (\(pendingCount))", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.borderedProminent)
                .help("Replace every listed file, with the same checks as Replace")
            }
            Toggle("Auto-replace", isOn: Binding(get: { autoReplace }, set: { on in
                if on { confirmingAuto = true } else { autoReplace = false; scanner.autoReplace = false }
            }))
            .toggleStyle(.switch)
            .controlSize(.small)
            .help("Replace each upgrade as soon as the scan finds it, with the same checks as Replace")
            if scanner.scanning {
                Button("Stop Scan") { scanner.stop() }
            } else {
                Menu {
                    Button("Rescan Everything") { scanner.start(rescanAll: true) }
                } label: {
                    Text(scanner.lastScan == nil ? "Scan Library" : "Resume Scan")
                } primaryAction: {
                    scanner.start()
                }
                .fixedSize()
                .disabled(!controller.ready)
            }
        }
        .padding(14)
        .glassPanel(cornerRadius: 16)
    }

    private func row(_ c: UpgradeCandidate) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(c.title).font(.body.weight(.medium)).lineLimit(1)
                Text(c.artist).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                if let m = c.message {
                    Text(m).font(.caption).foregroundStyle(c.status == .failed ? .red : .secondary).lineLimit(2)
                }
            }
            Spacer()
            Pill(text: c.current, tint: .secondary)
            Image(systemName: "arrow.right").foregroundStyle(.tertiary)
            Pill(text: c.pick.label.replacingOccurrences(of: "SoundCloud ", with: ""), symbol: "cloud.fill", tint: SourceKind.soundcloud.tint)
            switch c.status {
            case .found, .failed:
                Button("Listen") { if let u = URL(string: c.pick.url) { NSWorkspace.shared.open(u) } }
                Button("Replace…") { confirming = c }.buttonStyle(.borderedProminent)
                Menu {
                    Button("Reveal Current File") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: c.path)]) }
                    Button("Ignore") { scanner.ignore(c) }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize()
            case .replacing:
                ProgressView().controlSize(.small)
            case .replaced:
                Pill(text: "Replaced", symbol: "checkmark", tint: .green)
            case .ignored:
                EmptyView()
            }
        }
        .controlSize(.small)
        .padding(.vertical, 4)
    }
}
