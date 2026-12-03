import SwiftUI
import AppKit
import CrateCore

struct AttentionScreen: View {
    @Environment(QueueController.self) private var controller
    @State private var selected: QueueItem.ID?

    var body: some View {
        Group {
            if controller.attentionItems.isEmpty {
                TopMessage("All clear", symbol: "checkmark.seal", text: "Tracks Crate couldn't finish show up here.")
            } else {
                List(selection: $selected) {
                    ForEach(controller.attentionItems) { item in
                        HStack(spacing: 12) {
                            ArtworkThumb(url: item.metadata?.artworkURL)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).font(.headline).lineLimit(1)
                                Text(item.subtitle).foregroundStyle(.secondary).lineLimit(1)
                                Text(item.message ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                if let step = item.failureStep { Text("Step \(step) of 6").font(.caption2).foregroundStyle(.tertiary) }
                            }
                            Spacer()
                            if case .pickCandidate(let c)? = item.decision {
                                Pill(text: "\(c.count) sources", symbol: "list.bullet", tint: .accentColor)
                            }
                            Menu {
                                Button("Retry") { controller.retry(item, clearOverride: true) }
                                Button("Search YouTube for Sources") { Task { await controller.findSources(item) } }
                                Divider()
                                Button("Search Bandcamp") { open(search: "https://bandcamp.com/search?q=", item) }
                                Button("Search Beatport") { open(search: "https://www.beatport.com/search?q=", item) }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                        }
                        .padding(.vertical, 4)
                        .contextMenu { ItemActions(item: item) }
                        .tag(item.id)
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("Needs attention")
        .toolbar {
            Button {
                Task { await controller.updateEngines() }
            } label: {
                Label(controller.updatingEngines ? "Updating…" : "Update Engines", systemImage: "arrow.triangle.2.circlepath")
            }
            .labelStyle(.titleAndIcon)
            .disabled(controller.updatingEngines)
            .help("Upgrade spotDL, scdl and yt-dlp in Crate's environment")
            Button { copy(exportText) } label: { Label("Copy as Text", systemImage: "doc.on.doc") }
                .labelStyle(.titleAndIcon)
                .disabled(controller.attentionItems.isEmpty)
                .help("Copy this list as plain text")
        }
        .inspector(isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })) {
            // Fixed column limits on a stable container: if the limits followed
            // the content, live updates (logs, progress) would resize the split
            // view during AppKit's constraint pass and crash it.
            Group {
                if let id = selected, let item = controller.items.first(where: { $0.id == id }) { ItemInspector(item: item) }
            }
            .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .inspectorColumnWidth(min: 300, ideal: 360, max: 520)
        }
    }

    private func open(search base: String, _ item: QueueItem) {
        let q = [item.metadata?.displayArtist, item.metadata?.taggedTitle].compactMap { $0 }.joined(separator: " ")
        let term = q.isEmpty ? item.link.url.absoluteString : q
        if let url = URL(string: base + (term.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")) {
            NSWorkspace.shared.open(url)
        }
    }

    private var exportText: String {
        controller.attentionItems.map { i in
            "\(i.subtitle) – \(i.title)\n  \(i.link.url.absoluteString)\n  \(i.message ?? "")"
        }.joined(separator: "\n\n")
    }
}

struct HistoryScreen: View {
    @Environment(QueueController.self) private var controller
    @State private var search = ""
    @State private var selection = Set<HistoryEntry.ID>()
    @State private var result = ""
    @State private var order = HistorySort.load().comparators

    private var rows: [HistoryEntry] {
        let found = search.isEmpty ? controller.history
            : controller.history.filter { $0.title.localizedCaseInsensitiveContains(search) || $0.artist.localizedCaseInsensitiveContains(search) }
        return found.filter { result.isEmpty || $0.resultName == result }.sorted(using: order)
    }

    var body: some View {
        Group {
            if controller.history.isEmpty {
                TopMessage("No history yet", symbol: "clock", text: "Finished and skipped tracks are listed here.")
            } else {
                Table(rows, selection: $selection, sortOrder: $order) {
                    TableColumn("Title", value: \.title, comparator: .localizedStandard) { e in Text(e.title).lineLimit(1).help(e.title) }
                        .width(min: 110, ideal: 240)
                    TableColumn("Artist", value: \.artist, comparator: .localizedStandard) { e in Text(e.artist).lineLimit(1).help(e.artist) }
                        .width(min: 90, ideal: 200)
                    TableColumn("Source", value: \.sourceName, comparator: .localizedStandard) { e in Text(e.sourceName).lineLimit(1) }
                        .width(min: 60, ideal: 90)
                    TableColumn("Quality", value: \.qualityName, comparator: .localizedStandard) { e in Text(e.quality ?? "–").monospacedDigit().lineLimit(1).help(e.quality ?? "") }
                        .width(min: 60, ideal: 90)
                    TableColumn("Result", value: \.resultName, comparator: .localizedStandard) { e in Text(e.resultName).lineLimit(1).help(e.resultName) }
                        .width(min: 70, ideal: 115)
                    TableColumn("Date", value: \.date) { e in Text(Self.short(e.date)).monospacedDigit().lineLimit(1).help(e.date.formatted(date: .complete, time: .shortened)) }
                        .width(min: 110, ideal: 150)
                }
                .onChange(of: order) { _, o in HistorySort(o).save() }
                .contextMenu(forSelectionType: HistoryEntry.ID.self) { ids in
                    let picked = rows.filter { ids.contains($0.id) }
                    if !picked.isEmpty {
                        Button("Reveal in Finder") { reveal(picked) }.disabled(!picked.contains { $0.path != nil })
                        Button(picked.count == 1 ? "Copy Source Link" : "Copy Source Links") { copy(picked.map(\.sourceURL).joined(separator: "\n")) }
                    }
                } primaryAction: { ids in
                    reveal(rows.filter { ids.contains($0.id) })
                }
                .overlay {
                    if rows.isEmpty { TopMessage("No matches", symbol: "magnifyingglass", text: "") }
                }
            }
        }
        .searchable(text: $search, prompt: "Search history")
        .toolbar {
            ToolbarItem {
                Picker("Result", selection: $result) {
                    Text("All Results").tag("")
                    ForEach(Array(Set(controller.history.map(\.resultName))).sorted(), id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.menu)
                .help("Show only this result")
            }
        }
        .onChange(of: result) { _, _ in selection = [] }
        .navigationTitle("History")
    }

    private func reveal(_ entries: [HistoryEntry]) {
        let urls = entries.compactMap(\.path).filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
        if urls.isEmpty { NSSound.beep() } else { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }

    /// "Nov 30, 7:11 PM"; the year is added for earlier years.
    static func short(_ d: Date) -> String {
        var f = Date.FormatStyle.dateTime.month(.abbreviated).day().hour().minute()
        if !Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year) { f = f.year() }
        return d.formatted(f)
    }
}

struct SetupView: View {
    @Environment(QueueController.self) private var controller
    @Environment(\.dismiss) private var dismiss
    @State private var confirming: DependencyID?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Set up Crate").font(.title2.weight(.semibold))
            Text("Crate keeps its own copies of the download engines in ~/Library/Application Support/Crate, so your system Python is never touched. Nothing installs until you confirm it.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 0) {
                ForEach(controller.dependencies) { dep in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: dep.found ? "checkmark.circle.fill" : (dep.id.required ? "xmark.circle.fill" : "circle.dashed"))
                            .foregroundStyle(dep.found ? .green : (dep.id.required ? .red : .secondary))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(dep.id.title + (dep.id.required ? "" : " · needed from Phase 3")).font(.body.weight(.medium))
                            Text(dep.found ? dep.detail : dep.id.purpose).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        if !dep.found && dep.id != .homebrew {
                            Button("Install…") { confirming = dep.id }
                                .disabled(controller.installing != nil || blocked(dep.id))
                        } else if dep.id == .engines && dep.found {
                            Button("Reinstall…") { confirming = dep.id }.disabled(controller.installing != nil)
                        }
                    }
                    .padding(.vertical, 8)
                    Divider()
                }
            }

            if controller.installing != nil || !controller.installLog.isEmpty {
                ScrollView {
                    Text(controller.installLog.joined(separator: "\n"))
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .defaultScrollAnchor(.bottom)
                .frame(height: 140)
                .padding(8)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
            }

            HStack {
                if controller.installing != nil { ProgressView().controlSize(.small); Text("Installing…").foregroundStyle(.secondary) }
                Spacer()
                Button("Check Again") { Task { await controller.refreshDependencies() } }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!controller.missingRequired.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 560)
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), titleVisibility: .visible) {
            if let id = confirming {
                Button("Run") { Task { await controller.install(id) } }
                Button("Cancel", role: .cancel) {}
            }
        } message: {
            Text(confirming.map { Dependencies.installSteps(for: $0).map(\.display).joined(separator: "\n") } ?? "")
        }
        .task { await controller.refreshDependencies() }
    }

    private var confirmTitle: String { "Install \(confirming?.title ?? "")?" }

    /// The engines need uv first.
    private func blocked(_ id: DependencyID) -> Bool {
        let has: (DependencyID) -> Bool = { d in controller.dependencies.first { $0.id == d }?.found ?? false }
        if id == .engines { return !has(.uv) }
        return !has(.homebrew)
    }
}

struct SettingsView: View {
    @Environment(QueueController.self) private var controller
    @State private var library = AppSettings.libraryFolder.path
    @State private var cookies = AppSettings.cookiesFile?.path ?? ""
    @State private var concurrency = AppSettings.concurrency
    @State private var opus = AppSettings.opusFallback
    @State private var tolerance = AppSettings.durationTolerance
    @State private var bestQuality = AppSettings.preferBestQuality
    @State private var clientID = Keychain.get("spotify-client-id") ?? ""
    @State private var clientSecret = Keychain.get("spotify-client-secret") ?? ""
    @State private var odesliKey = Keychain.get("odesli-api-key") ?? ""
    @State private var saved = false

    var body: some View {
        Form {
            Section("Library") {
                LabeledContent("Library folder") {
                    HStack {
                        Text(library).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Choose…") { choose(directory: true) { url in
                            library = url.path
                            AppSettings.libraryFolder = url
                            Task { await controller.libraryFolderChanged() }
                        } }
                    }
                }
                LabeledContent("Duplicate length tolerance") {
                    Stepper(value: $tolerance, in: 0.5...10, step: 0.5) { Text(String(format: "%.1f s", tolerance)).monospacedDigit() }
                        .onChange(of: tolerance) { _, v in AppSettings.durationTolerance = v }
                }
            }
            Section("Downloads") {
                LabeledContent("YouTube Music cookies") {
                    HStack {
                        Text(cookies.isEmpty ? "None (expect 128 kbps)" : cookies).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Choose…") { choose(directory: false) { url in cookies = url.path; AppSettings.cookiesFile = url } }
                        if !cookies.isEmpty { Button("Clear") { cookies = ""; AppSettings.cookiesFile = nil } }
                    }
                }
                Toggle(isOn: $bestQuality) {
                    Text("Look for higher-quality sources")
                    Text("Before using YouTube Music (AAC 128, or 256 with cookies), check the artist's own SoundCloud upload for AAC 160 or a downloadable original.")
                }
                .onChange(of: bestQuality) { _, v in AppSettings.preferBestQuality = v }
                Picker("Opus fallback format", selection: $opus) {
                    ForEach(OpusFallback.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .onChange(of: opus) { _, v in AppSettings.opusFallback = v }
                Stepper("Simultaneous downloads: \(concurrency)", value: $concurrency, in: 1...6)
                    .onChange(of: concurrency) { _, v in AppSettings.concurrency = v }
            }
            Section {
                TextField("Client ID", text: $clientID)
                SecureField("Client secret", text: $clientSecret)
                HStack {
                    Spacer()
                    Button("Save to Keychain") {
                        Keychain.set("spotify-client-id", clientID.trimmingCharacters(in: .whitespaces))
                        Keychain.set("spotify-client-secret", clientSecret.trimmingCharacters(in: .whitespaces))
                        saved = true
                    }
                }
                if saved { Text("Saved.").font(.caption).foregroundStyle(.secondary) }
            } header: {
                Text("Spotify developer app")
            } footer: {
                Text("Only used when spotDL's default mode can't read a link. Stored in your Keychain.").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                SecureField("song.link API key (optional)", text: $odesliKey)
                    .onSubmit { Keychain.set("odesli-api-key", odesliKey) }
                    .onChange(of: odesliKey) { _, v in Keychain.set("odesli-api-key", v) }
            } header: {
                Text("Cross-platform lookup")
            } footer: {
                Text("song.link works without a key at low volume.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .padding(.vertical, 8)
    }

    private func choose(directory: Bool, _ done: (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = directory
        panel.canChooseFiles = !directory
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { done(url) }
    }
}
