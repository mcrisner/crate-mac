import SwiftUI
import AppKit
import UniformTypeIdentifiers
import CrateCore

struct QueueScreen: View {
    @Environment(QueueController.self) private var controller
    @State private var text = ""
    @State private var clipboardHasLink = false
    @State private var lastChangeCount = -1
    @State private var selected: QueueItem.ID?
    @State private var dropTargeted = false
    @State private var showRekordbox = false
    private let clipboardTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            if let notice = controller.queueNotice {
                HStack {
                    Label(notice, systemImage: "hourglass").font(.callout)
                    Spacer()
                    Button("Resume Now") { controller.resumeQueueNow() }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(.orange.opacity(0.12))
            }
            pasteBox
                .padding(16)
            Divider()
            if controller.activeItems.isEmpty {
                ContentUnavailableView("Nothing queued", systemImage: "music.note.list",
                                       description: Text("Paste Spotify, SoundCloud, or Apple Music links above."))
                    .frame(maxHeight: .infinity)
            } else {
                List(selection: $selected) {
                    ForEach(controller.batches) { batch in
                        let members = controller.items(in: batch)
                        if !members.isEmpty {
                            Section {
                                ForEach(members) { item in QueueRow(item: item).tag(item.id) }
                            } header: {
                                BatchHeader(batch: batch, members: members)
                            }
                        }
                    }
                    let singles = controller.activeItems.filter { $0.batchID == nil }
                    if !singles.isEmpty {
                        Section(controller.batches.isEmpty ? "" : "Tracks") {
                            ForEach(singles) { item in QueueRow(item: item).tag(item.id) }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("Queue")
        .toolbar {
            ToolbarItemGroup {
                if clipboardHasLink {
                    Button { pasteFromClipboard() } label: { Label("Paste from Clipboard", systemImage: "doc.on.clipboard") }
                        .help("Queue the link on the clipboard")
                }
                Button { controller.clearFinished() } label: { Label("Clear Finished", systemImage: "checkmark.circle") }
                    .help("Remove finished items from the queue")
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([AppSettings.libraryFolder])
                } label: { Label("Reveal Library", systemImage: "folder") }
                    .help("Show the library folder in Finder")
                Button { showRekordbox = true } label: { Label("rekordbox", systemImage: "music.note.list") }
                    .help("How to bring Crate playlists into rekordbox")
            }
        }
        .inspector(isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })) {
            if let id = selected, let item = controller.items.first(where: { $0.id == id }) {
                ItemInspector(item: item)
                    .inspectorColumnWidth(min: 300, ideal: 360)
            }
        }
        .sheet(isPresented: $showRekordbox) { RekordboxGuide() }
        .onReceive(clipboardTimer) { _ in checkClipboard() }
        .onAppear { checkClipboard() }
    }

    private var pasteBox: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 70, maxHeight: 120)
                if text.isEmpty {
                    Text("Paste Spotify, SoundCloud, or Apple Music links, one per line")
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .padding(10)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(dropTargeted ? Color.accentColor : Color.secondary.opacity(0.2), lineWidth: dropTargeted ? 2 : 1))
            .onDrop(of: [.url, .plainText], isTargeted: $dropTargeted, perform: handleDrop)

            HStack {
                if let notice = controller.lastNotice {
                    Text(notice).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Add to Queue") { submit() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !controller.ready)
            }
        }
    }

    private func submit() {
        controller.lastNotice = nil
        if controller.add(text: text) > 0 { text = "" }
    }

    private func pasteFromClipboard() {
        guard let s = NSPasteboard.general.string(forType: .string) else { return }
        controller.lastNotice = nil
        controller.add(text: s)
    }

    private func checkClipboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChangeCount else { return }
        lastChangeCount = pb.changeCount
        let s = pb.string(forType: .string) ?? ""
        clipboardHasLink = s.count < 100_000 && !LinkDetector.detect(in: s).isEmpty
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        for p in providers {
            if p.canLoadObject(ofClass: URL.self) {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { Task { @MainActor in controller.add(text: url.absoluteString) } }
                }
            } else if p.canLoadObject(ofClass: String.self) {
                _ = p.loadObject(ofClass: String.self) { s, _ in
                    if let s { Task { @MainActor in controller.add(text: s) } }
                }
            }
        }
        return true
    }
}

struct QueueRow: View {
    @Environment(QueueController.self) private var controller
    let item: QueueItem

    var body: some View {
        HStack(spacing: 12) {
            ArtworkThumb(url: item.metadata?.artworkURL)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.headline).lineLimit(1)
                Text(item.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                if let msg = item.message, item.stage != .ready {
                    Text(msg).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                if !item.flags.isEmpty {
                    Text(item.flags.joined(separator: " · ")).font(.caption).foregroundStyle(.orange).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Badge(text: item.link.source.label, symbol: sourceSymbol)
            if let p = item.probe {
                Badge(text: p.badge, symbol: p.isLossless ? "waveform" : "waveform.path", tint: (p.kbps ?? 999) < 128 && !p.isLossless ? .orange : .secondary)
            }
            StageView(item: item).frame(width: 150, alignment: .trailing)
        }
        .padding(.vertical, 4)
        .contextMenu { ItemActions(item: item) }
    }

    private var sourceSymbol: String {
        switch item.link.source {
        case .spotify: "dot.radiowaves.left.and.right"
        case .soundcloud: "cloud"
        case .appleMusic: "applelogo"
        case .youtube: "play.rectangle"
        case .bandcamp: "music.note.house"
        }
    }
}

struct StageView: View {
    @Environment(QueueController.self) private var controller
    let item: QueueItem

    var body: some View {
        switch item.stage {
        case .needsDecision:
            DecisionButtons(item: item)
        case .downloading:
            VStack(alignment: .trailing, spacing: 3) {
                label
                ProgressView(value: item.progress ?? 0).frame(width: 110)
            }
        default:
            label
        }
    }

    private var label: some View {
        HStack(spacing: 5) {
            if item.stage.isActive && !item.paused { ProgressView().controlSize(.small) }
            Image(systemName: symbol).foregroundStyle(tint)
            Text(item.paused ? "Paused" : item.stage.label).font(.callout).foregroundStyle(item.stage.isTerminal ? .secondary : .primary)
        }
    }

    private var symbol: String {
        if item.paused { return "pause.circle" }
        switch item.stage {
        case .ready: return "checkmark.circle.fill"
        case .alreadyInLibrary: return "checkmark.circle"
        case .needsAttention: return "exclamationmark.triangle.fill"
        case .cancelled: return "xmark.circle"
        case .queued: return "clock"
        default: return "circle.dotted"
        }
    }

    private var tint: Color {
        switch item.stage {
        case .ready: .green
        case .needsAttention: .orange
        default: .secondary
        }
    }
}

struct DecisionButtons: View {
    @Environment(QueueController.self) private var controller
    let item: QueueItem

    var body: some View {
        switch item.decision {
        case .differentLength:
            HStack(spacing: 6) {
                Button("Skip") { controller.skipAsDuplicate(item) }
                Button("Download") { controller.downloadAnyway(item) }.buttonStyle(.borderedProminent)
            }.controlSize(.small)
        case .verification:
            HStack(spacing: 6) {
                Button("Discard") { controller.discardStaged(item) }
                Button("Keep") { controller.keepStaged(item) }.buttonStyle(.borderedProminent)
            }.controlSize(.small)
        case .betterVersion:
            HStack(spacing: 6) {
                Button("Keep Mine") { controller.keepExisting(item) }
                Button("Add Copy") { controller.addBetterCopy(item) }.buttonStyle(.borderedProminent)
            }.controlSize(.small)
            .help("Adding a copy never replaces your file. If you swap it in rekordbox, the new file has a new path and won't carry your cues.")
        case .pickCandidate(let c):
            Text("\(c.count) sources to pick from").font(.caption).foregroundStyle(.secondary)
        case nil:
            EmptyView()
        }
    }
}

struct ItemActions: View {
    @Environment(QueueController.self) private var controller
    let item: QueueItem

    var body: some View {
        if item.stage.isActive || item.stage == .queued {
            if item.paused {
                Button("Resume") { controller.resume(item) }
            } else {
                Button("Pause") { controller.pause(item) }
            }
            Button("Cancel") { controller.cancel(item) }
        }
        if item.stage == .needsAttention || item.stage == .cancelled {
            Button("Retry") { controller.retry(item, clearOverride: true) }
        }
        if let path = item.finalPath ?? item.existingFile.map({ URL(fileURLWithPath: $0.path) }) {
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([path]) }
        }
        Button("Copy Diagnostics") { copy(item.diagnostics) }
        Divider()
        Button("Remove from Queue", role: .destructive) { controller.remove(item) }
    }
}

func copy(_ s: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
}

struct Badge: View {
    let text: String
    var symbol: String? = nil
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(text).font(.caption.weight(.medium)).monospacedDigit()
        }
        .padding(.horizontal, 7).padding(.vertical, 3)
        .foregroundStyle(tint)
        .background(tint.opacity(0.12), in: Capsule())
        .fixedSize()
    }
}

struct ArtworkThumb: View {
    let url: URL?
    var size: CGFloat = 44

    var body: some View {
        AsyncImage(url: url) { phase in
            if let img = phase.image {
                img.resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Rectangle().fill(.quaternary)
                    Image(systemName: "music.note").foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

struct ItemInspector: View {
    @Environment(QueueController.self) private var controller
    let item: QueueItem

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                ArtworkThumb(url: item.metadata?.artworkURL, size: 72)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.headline)
                    Text(item.subtitle).foregroundStyle(.secondary)
                    if let a = item.metadata?.album { Text(a).font(.caption).foregroundStyle(.secondary) }
                }
            }
            if case .differentLength(let files)? = item.decision {
                GroupBox("Already in your library") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("This link: \(fmt(item.metadata?.duration))").font(.callout)
                        ForEach(files) { f in
                            HStack {
                                Text(URL(fileURLWithPath: f.path).lastPathComponent).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(fmt(f.duration)).monospacedDigit().foregroundStyle(.secondary)
                            }.font(.callout)
                        }
                        DecisionButtons(item: item)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if case .betterVersion(let existing, _, let newBadge)? = item.decision {
                GroupBox("Better version available") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("New: \(newBadge)").font(.callout)
                        Text("Yours: \(URL(fileURLWithPath: existing.path).lastPathComponent)").font(.callout).lineLimit(1).truncationMode(.middle)
                        Label("Crate never replaces your file. If you add the copy and switch to it in rekordbox, it's a new file path, so its cues, loops, and analysis won't carry over.", systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                        DecisionButtons(item: item)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if item.stage == .needsAttention {
                RecoveryPanel(item: item)
            }
            HStack {
                Button("Copy Diagnostics") { copy(item.diagnostics) }
                if let path = item.finalPath ?? item.existingFile.map({ URL(fileURLWithPath: $0.path) }) {
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([path]) }
                }
            }
            Text("Log").font(.subheadline.weight(.semibold))
            ScrollView {
                Text(item.log.joined(separator: "\n"))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.bottom)
        }
        .padding()
    }

    private func fmt(_ d: Double?) -> String {
        guard let d else { return "unknown length" }
        return String(format: "%d:%02d", Int(d) / 60, Int(d) % 60)
    }
}

struct BatchHeader: View {
    let batch: Batch
    let members: [QueueItem]

    var body: some View {
        let finished = members.filter { $0.stage.isTerminal || $0.stage == .needsAttention || $0.stage == .needsDecision }.count
        HStack(spacing: 8) {
            Image(systemName: batch.link.kind == .album ? "square.stack" : "music.note.list")
            Text(batch.title).font(.headline)
            Text("· \(batch.link.source.label) \(batch.link.kind.rawValue)").foregroundStyle(.secondary)
            Spacer()
            if let s = batch.summary {
                Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            } else {
                Text("\(finished) of \(members.count)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                ProgressView(value: Double(finished), total: Double(max(members.count, 1))).frame(width: 80)
            }
        }
        .padding(.vertical, 4)
    }
}

/// Steps 3–5 for an item that needs attention: candidates from YouTube and
/// song.link, plus any pasted link. The original metadata is always kept.
struct RecoveryPanel: View {
    @Environment(QueueController.self) private var controller
    let item: QueueItem
    @State private var pasted = ""

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                if let step = item.failureStep {
                    Text("Reached step \(step) of 6 in failure handling").font(.caption).foregroundStyle(.secondary)
                }
                if case .pickCandidate(let candidates)? = item.decision {
                    ForEach(candidates) { c in
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(c.title).lineLimit(1)
                                Text([c.origin, c.channel, c.duration.map(Self.time)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button("Open") { if let u = URL(string: c.url) { NSWorkspace.shared.open(u) } }
                            Button("Use") { controller.useSource(c.url, for: item) }.buttonStyle(.borderedProminent)
                        }
                        .controlSize(.small)
                    }
                    if let d = item.metadata?.duration {
                        Text("The original is \(Self.time(d)).").font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    TextField("Paste any link to use instead", text: $pasted)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(use)
                    Button("Use Link", action: use).disabled(pasted.isEmpty)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text("Find another source")
        }
    }

    private func use() {
        controller.useSource(pasted, for: item)
        pasted = ""
    }

    static func time(_ d: Double) -> String { String(format: "%d:%02d", Int(d) / 60, Int(d) % 60) }
}
