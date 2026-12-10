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
    @State private var staged: [StagedLink] = []
    /// Groups folded shut: batch IDs, and `singlesKey` for "Tracks".
    @State private var collapsed: Set<UUID> = []
    private static let singlesKey = UUID()
    private let clipboardTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        SideDetail(showing: selectedItem != nil, close: { selected = nil }) {
            main
        } detail: {
            if let item = selectedItem { ItemInspector(item: item) }
        }
        .onDrop(of: [.url, .plainText], isTargeted: $dropTargeted, perform: handleDrop)
        .navigationTitle("Queue")
        .toolbar {
            ToolbarItemGroup {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([AppSettings.libraryFolder])
                } label: { Label("Library", systemImage: "folder").toolbarLabel(last: false) }
                    .help("Show the library folder in Finder")
                Button { showRekordbox = true } label: { Label("rekordbox", systemImage: "music.note.list").toolbarLabel(first: false) }
                    .help("How to bring Crate playlists into rekordbox")
            }
        }
        .sheet(isPresented: $showRekordbox) { RekordboxGuide() }
        .onReceive(clipboardTimer) { _ in checkClipboard() }
        .onAppear { checkClipboard() }
    }

    private var selectedItem: QueueItem? {
        selected.flatMap { id in controller.items.first { $0.id == id } }
    }

    private func toggle(_ id: UUID) {
        withAnimation(.snappy(duration: 0.2)) {
            if collapsed.contains(id) { collapsed.remove(id) } else { collapsed.insert(id) }
        }
    }

    private var main: some View {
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
            if nothingToShow {
                TopMessage("Nothing queued", symbol: "music.note.list", text: "Paste Spotify, SoundCloud, or Apple Music links above.")
            } else {
                if !controller.completedItems.isEmpty {
                    HStack {
                        Text("\(controller.completedItems.count) completed").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                        Spacer()
                        Button("Clear Completed") { controller.clearFinished() }
                            .help("Remove finished tracks from this page. Files and rekordbox playlists aren't affected.")
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                }
                List(selection: $selected) {
                    ForEach(controller.batches) { batch in
                        let members = controller.items(in: batch)
                        let visible = controller.visibleItems(in: batch)
                        if !visible.isEmpty {
                            BatchHeader(batch: batch, members: members, collapsed: collapsed.contains(batch.id)) { toggle(batch.id) }
                                .listRowSeparator(.hidden)
                                .selectionDisabled()
                            if !collapsed.contains(batch.id) {
                                ForEach(visible) { item in QueueRow(item: item).tag(item.id) }
                            }
                        }
                    }
                    let singles = controller.activeItems.filter { $0.batchID == nil }
                    if !singles.isEmpty {
                        if controller.batches.contains(where: { !controller.visibleItems(in: $0).isEmpty }) {
                            GroupHeading(title: "Tracks", count: singles.count, collapsed: collapsed.contains(Self.singlesKey)) { toggle(Self.singlesKey) }
                                .selectionDisabled()
                            if !collapsed.contains(Self.singlesKey) {
                                ForEach(singles) { item in QueueRow(item: item).tag(item.id) }
                            }
                        } else {
                            ForEach(singles) { item in QueueRow(item: item).tag(item.id) }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private var nothingToShow: Bool {
        !controller.activeItems.contains { $0.batchID == nil } && controller.batches.allSatisfy { controller.visibleItems(in: $0).isEmpty }
    }

    private var detected: [DetectedLink] { LinkDetector.detect(in: text) }
    /// Links waiting to be queued: staged when you press Return.
    private var pending: [DetectedLink] { staged.map(\.link) + detected.filter { d in !staged.contains { $0.link == d } } }

    private var pasteBox: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "link").font(.title3).foregroundStyle(.secondary)
                editor
                if clipboardHasLink && text.isEmpty && staged.isEmpty {
                    Button("Paste Link") { pasteFromClipboard() }.help("Add the link on the clipboard")
                }
                Button(pending.count > 1 ? "Add \(pending.count) to Queue" : "Add to Queue") { submit() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(pending.isEmpty || !controller.ready || staged.contains { $0.failed })
                    .fixedSize()
            }
            if !staged.isEmpty {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(staged) { s in
                            LinkCard(staged: s) { staged.removeAll { $0.id == s.id } }
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 190)
                .fixedSize(horizontal: false, vertical: staged.count <= 3)
            }
            if let notice = controller.lastNotice, pending.isEmpty {
                Text(notice).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            } else if !detected.isEmpty {
                Text("Press Return to check \(detected.count == 1 ? "this link" : "these links")")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .glassPanel(cornerRadius: 18, tint: dropTargeted ? .accentColor : nil)
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: 2)
                .opacity(dropTargeted ? 1 : 0)
        )
        .animation(.easeOut(duration: 0.15), value: dropTargeted)
        .animation(.snappy, value: staged.map(\.id))
    }

    /// One line when empty; grows with its text, up to five lines.
    private var editor: some View {
        Text(text.isEmpty ? " " : text + " ")
            .font(.title3)
            .lineLimit(5)
            .padding(.horizontal, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .hidden()
            .overlay {
                TextEditor(text: $text)
                    .font(.title3)
                    .scrollContentBackground(.hidden)
                    .scrollIndicators(.never)
                    .onKeyPress(.return, phases: .down) { press in
                        // Return stages the links as cards; Shift-Return types a new line.
                        if press.modifiers.contains(.shift) { return .ignored }
                        if press.modifiers.contains(.command) { submit(); return .handled }
                        return stageText() ? .handled : .ignored
                    }
                    .onChange(of: text) { _, new in
                        // A paste that ends in a newline stages right away.
                        if new.hasSuffix("\n"), !LinkDetector.detect(in: new).isEmpty { _ = stageText() }
                    }
            }
            .overlay(alignment: .leading) {
                if text.isEmpty {
                    Text(staged.isEmpty ? "Paste or drop Spotify, SoundCloud, or Apple Music links" : "Add another link")
                        .font(.title3).foregroundStyle(.tertiary).lineLimit(1)
                        .padding(.leading, 5).allowsHitTesting(false)
                }
            }
    }

    /// Moves the links in the text field into cards and starts loading
    /// what each one points to. Returns false if there were no links.
    @discardableResult
    private func stageText() -> Bool {
        let links = LinkDetector.detect(in: text)
        guard !links.isEmpty else { return false }
        for link in links where !staged.contains(where: { $0.link == link }) {
            let s = StagedLink(link: link)
            staged.append(s)
            Task {
                do { s.preview = try await LinkPreviewer.fetch(link) } catch { s.error = error.localizedDescription }
                s.loading = false
            }
        }
        text = ""
        controller.lastNotice = nil
        return true
    }

    private func submit() {
        controller.lastNotice = nil
        let links = pending
        guard !links.isEmpty else { return }
        let previews = Dictionary(staged.compactMap { s in s.preview.map { (s.link, $0) } }, uniquingKeysWith: { a, _ in a })
        if controller.add(links: links, previews: previews) > 0 {
            text = ""
            staged = []
        }
    }

    private func pasteFromClipboard() {
        guard let s = NSPasteboard.general.string(forType: .string) else { return }
        text = s
        stageText()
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
                    if let url { Task { @MainActor in text = url.absoluteString; stageText() } }
                }
            } else if p.canLoadObject(ofClass: String.self) {
                _ = p.loadObject(ofClass: String.self) { s, _ in
                    if let s { Task { @MainActor in text = s; stageText() } }
                }
            }
        }
        return true
    }
}

struct QueueRow: View {
    @Environment(QueueController.self) private var controller
    let item: QueueItem
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            ArtworkThumb(url: item.artworkURL, size: 42)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.body.weight(.medium)).lineLimit(1).help(item.title)
                HStack(spacing: 6) {
                    Text(item.subtitle).foregroundStyle(.secondary).lineLimit(1)
                    if let msg = item.message, item.stage != .ready {
                        Text("·").foregroundStyle(.tertiary)
                        Text(msg).foregroundStyle(.secondary).lineLimit(1).help(msg)
                    }
                }
                .font(.callout)
                if !item.flags.isEmpty {
                    Label(item.flags.joined(separator: " · "), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .leading, spacing: 4) {
                Pill(text: item.link.source.label, symbol: item.link.source.symbol, tint: item.link.source.tint)
                if let p = item.probe {
                    Pill(text: p.badge, symbol: p.isLossless ? "waveform" : nil,
                         tint: (p.kbps ?? 999) < 120 && !p.isLossless ? .orange : .secondary)
                        .help(p.badge)
                }
            }
            .frame(width: 120, alignment: .leading)
            StageView(item: item).frame(width: 160, alignment: .leading)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .contextMenu { ItemActions(item: item) }
    }
}

struct StageView: View {
    @Environment(QueueController.self) private var controller
    let item: QueueItem

    var body: some View {
        switch item.stage {
        case .needsDecision:
            DecisionButtons(item: item)
        case .downloading, .resolving where item.progress != nil:
            VStack(alignment: .leading, spacing: 3) {
                label
                ProgressView(value: item.progress ?? 0).frame(width: 110)
            }
        default:
            label
        }
    }

    private var label: some View {
        HStack(spacing: 6) {
            if item.stage.isActive && !item.paused { ProgressView().controlSize(.mini) }
            Pill(text: item.paused ? "Paused" : item.stage.label, symbol: symbol, tint: item.paused ? .secondary : kept ? .orange : item.stage.tint)
                .help(kept ? "Kept despite a check: \(item.flags.joined(separator: "; "))" : "")
        }
    }

    private var kept: Bool { item.stage == .ready && item.keptDespiteCheck }

    private var symbol: String {
        if kept { return "exclamationmark.triangle.fill" }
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
        if item.stage == .needsAttention {
            Button("Resolve") { controller.resolve(item) }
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
                ArtworkThumb(url: item.artworkURL, size: 72)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.headline)
                    Text(item.subtitle).foregroundStyle(.secondary)
                    if let a = item.metadata?.album { Text(a).font(.caption).foregroundStyle(.secondary) }
                }
                .padding(.trailing, 24)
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
            if case .verification(let issue, _)? = item.decision {
                GroupBox("A check didn't pass") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(issue).font(.callout).fixedSize(horizontal: false, vertical: true)
                        DecisionButtons(item: item)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if showSources {
                RecoveryPanel(item: item)
            }
            HStack {
                Button("Copy Diagnostics") { copy(item.diagnostics) }
                if let path = item.finalPath ?? item.existingFile.map({ URL(fileURLWithPath: $0.path) }) {
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([path]) }
                }
            }
            Spacer(minLength: 0)
        }
        .padding()
    }

    /// Failed, or held because a check didn't pass: offer other sources.
    private var showSources: Bool {
        if item.stage == .needsAttention { return true }
        if case .verification? = item.decision { return true }
        return false
    }

    private func fmt(_ d: Double?) -> String {
        guard let d else { return "unknown length" }
        return String(format: "%d:%02d", Int(d) / 60, Int(d) % 60)
    }
}

/// Small arrow that folds a group open or shut.
struct Disclosure: View {
    let collapsed: Bool
    let toggle: () -> Void
    var body: some View {
        Button(action: toggle) {
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(collapsed ? 0 : 90))
                .frame(width: 14, height: 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(collapsed ? "Show tracks" : "Hide tracks")
    }
}

/// "Tracks" above single tracks, foldable like a playlist.
struct GroupHeading: View {
    let title: String
    let count: Int
    let collapsed: Bool
    let toggle: () -> Void
    var body: some View {
        HStack(spacing: 6) {
            Disclosure(collapsed: collapsed, toggle: toggle)
            Text(title).font(.headline)
            Text("\(count)").font(.callout).foregroundStyle(.secondary).monospacedDigit()
            Spacer()
        }
        .padding(.top, 8).padding(.bottom, 2)
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .listRowSeparator(.hidden)
    }
}

struct BatchHeader: View {
    let batch: Batch
    let members: [QueueItem]
    var collapsed = false
    var toggle: () -> Void = {}

    var body: some View {
        let done = members.filter { $0.stage == .ready }.count
        let already = members.filter { $0.stage == .alreadyInLibrary }.count
        let attention = members.filter { $0.stage == .needsAttention || $0.stage == .needsDecision }.count
        let working = members.filter { $0.stage.isActive }.count
        let finished = done + already + attention + members.filter { $0.stage == .cancelled }.count
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Disclosure(collapsed: collapsed, toggle: toggle)
                Image(systemName: batch.link.kind == .album ? "square.stack.fill" : "music.note.list")
                    .foregroundStyle(batch.link.source.tint)
                Text(batch.title).font(.headline)
                Text("\(batch.link.source.label) \(batch.link.kind.rawValue) · \(members.count) tracks")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                if batch.xmlWritten {
                    Pill(text: "In rekordbox Inbox", symbol: "checkmark", tint: .green)
                }
            }
            HStack(spacing: 6) {
                if done > 0 { Pill(text: "\(done) downloaded", tint: .green) }
                if already > 0 { Pill(text: "\(already) already in library") }
                if working > 0 { Pill(text: "\(working) in progress", tint: .accentColor) }
                if attention > 0 { Pill(text: "\(attention) need attention", tint: .orange) }
                Spacer()
                Text("\(finished) of \(members.count)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            ForEach(batch.notes, id: \.self) { n in
                Label(n, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
            ProgressView(value: Double(finished), total: Double(max(members.count, 1)))
                .tint(attention > 0 ? .orange : .accentColor)
        }
        .padding(.vertical, 6)
        .textCase(nil)
    }
}

/// Other sources for a track that needs attention or failed a check:
/// YouTube and SoundCloud found in Crate (the artist's own uploads first),
/// Bandcamp and Beatport in your browser, or any pasted link. The original
/// metadata is always kept, and a source you pick is kept without asking again.
struct RecoveryPanel: View {
    @Environment(QueueController.self) private var controller
    let item: QueueItem
    @State private var pasted = ""

    private var candidates: [Candidate] {
        if let c = item.candidates { return c }
        if case .pickCandidate(let c)? = item.decision { return c }
        return []
    }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                if item.stage == .needsAttention, let step = item.failureStep {
                    Text("Reached step \(step) of 6 in failure handling").font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    Button { Task { await controller.findSources(item) } } label: {
                        Label(candidates.isEmpty ? "Search YouTube and SoundCloud" : "Search Again", systemImage: "magnifyingglass")
                    }
                    .disabled(item.searchingSources || item.metadata == nil)
                    if item.searchingSources { ProgressView().controlSize(.small) }
                    Spacer(minLength: 0)
                    Menu("Web") {
                        Button("Search YouTube") { openSearch(.youtube, item) }
                        Button("Search SoundCloud") { openSearch(.soundcloud, item) }
                        Button("Search Bandcamp") { openSearch(.bandcamp, item) }
                        Button("Search Beatport") { openSearch(.beatport, item) }
                    }
                    .fixedSize()
                    .help("Search in your browser; paste the link you find below")
                }
                ForEach(candidates) { c in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(c.title).lineLimit(1).help(c.title)
                            Text([c.origin, c.channel, c.duration.map(Self.time)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Button("Open") { if let u = URL(string: c.url) { NSWorkspace.shared.open(u) } }
                        Button("Use") { controller.useSource(c.url, for: item) }.buttonStyle(.borderedProminent)
                    }
                    .controlSize(.small)
                }
                if !candidates.isEmpty, let d = item.metadata?.duration {
                    Text("The original is \(Self.time(d)). The artist's own uploads are listed first, then the closest length.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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

enum WebSearch: String {
    case youtube = "https://www.youtube.com/results?search_query="
    case soundcloud = "https://soundcloud.com/search?q="
    case bandcamp = "https://bandcamp.com/search?q="
    case beatport = "https://www.beatport.com/search?q="
}

@MainActor
func openSearch(_ site: WebSearch, _ item: QueueItem) {
    let q = [item.metadata?.displayArtist, item.metadata?.taggedTitle].compactMap { $0 }.joined(separator: " ")
    let term = q.isEmpty ? item.title : q
    if let url = URL(string: site.rawValue + (term.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")) {
        NSWorkspace.shared.open(url)
    }
}

/// A pasted link after Return: loading, then what it points to (or why not).
@Observable
final class StagedLink: Identifiable {
    let id = UUID()
    let link: DetectedLink
    var preview: LinkPreview?
    var error: String?
    var loading = true
    var failed: Bool { error != nil }
    init(link: DetectedLink) { self.link = link }
}

struct LinkCard: View {
    let staged: StagedLink
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            ArtworkThumb(url: staged.preview?.artworkURL, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                if let p = staged.preview {
                    Text(p.title).font(.body.weight(.medium)).lineLimit(1)
                    Text([p.subtitle, p.detail].compactMap { $0 }.joined(separator: " · "))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                } else if let e = staged.error {
                    Text(staged.link.url.absoluteString).font(.callout).lineLimit(1).truncationMode(.middle)
                    Text(e).font(.callout).foregroundStyle(.red).lineLimit(1)
                } else {
                    Text("\(staged.link.source.label) \(staged.link.kind.rawValue)").font(.body.weight(.medium))
                    Text("Loading…").font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Pill(text: staged.link.source.label, symbol: staged.link.source.symbol, tint: staged.link.source.tint)
            Group {
                if staged.loading {
                    ProgressView().controlSize(.small)
                } else if staged.failed {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
                } else {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            .frame(width: 18)
            Button(action: remove) { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Remove this link")
        }
        .padding(8)
        .background(.background.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
