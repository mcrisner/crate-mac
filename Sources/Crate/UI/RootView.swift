import SwiftUI
import AppKit
import CrateCore

enum SidebarItem: String, Hashable, CaseIterable, Identifiable {
    case search, queue, attention, upgrades, history
    var id: String { rawValue }
    var title: String { switch self { case .queue: "Queue"; case .search: "Search"; case .upgrades: "Upgrades"; case .attention: "Needs attention"; case .history: "History" } }
    var symbol: String { switch self { case .queue: "tray.and.arrow.down"; case .search: "magnifyingglass"; case .upgrades: "arrow.up.circle"; case .attention: "exclamationmark.triangle"; case .history: "clock" } }
}

struct RootView: View {
    @Environment(QueueController.self) private var controller
    @State private var selection: SidebarItem? = .search
    @State private var showSetup = false
    @State private var search = SearchModel()

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(visibleItems) { item in
                    Label(item.title, systemImage: item.symbol)
                        .badge(badge(for: item))
                        .tag(item)
                }
            }
            .frame(minWidth: 180, maxWidth: .infinity)
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 300)
            .safeAreaInset(edge: .bottom) {
                HStack(alignment: .center, spacing: 6) {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([AppSettings.libraryFolder])
                    } label: {
                        HStack(alignment: .center, spacing: 8) {
                            Image(systemName: "folder.fill").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(AppSettings.libraryFolder.lastPathComponent).font(.callout.weight(.medium))
                                Text([controller.indexStatus, controller.fingerprintStatus].compactMap { $0 }.joined(separator: "\n"))
                                    .font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Reveal the library folder in Finder")
                    SettingsLink {
                        Image(systemName: "gearshape").font(.body).foregroundStyle(.secondary)
                            .frame(width: 26, height: 26).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Settings")
                }
                .padding(12)
            }
        } detail: {
            Group {
                switch selection ?? .search {
                case .queue: QueueScreen()
                case .search: SearchScreen(model: search)
                case .upgrades: UpgradesScreen()
                case .attention: AttentionScreen()
                case .history: HistoryScreen()
                }
            }
            // A fixed minimum so row content (pills, progress text) never
            // changes the column's size limits while it updates.
            .frame(minWidth: 520, maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
        }
        .confirmationDialog("Clear history?", isPresented: Binding(get: { controller.askClearHistory }, set: { controller.askClearHistory = $0 }), titleVisibility: .visible) {
            Button("Clear \(controller.history.count) Entries", role: .destructive) { controller.clearHistory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This empties the History list and can't be undone. Your files and playlists aren't affected.")
        }
        .sheet(isPresented: $showSetup) { SetupView().environment(controller) }
        .onChange(of: controller.attentionItems.isEmpty) { _, empty in
            if empty && selection == .attention { selection = .queue }
        }
        .onChange(of: controller.dependencies.map(\.found)) { _, _ in
            if !controller.missingRequired.isEmpty { showSetup = true }
        }
    }

    /// Needs attention only appears when something is in it.
    private var visibleItems: [SidebarItem] {
        SidebarItem.allCases.filter { $0 != .attention || !controller.attentionItems.isEmpty }
    }

    private func badge(for item: SidebarItem) -> Int {
        switch item {
        case .queue: controller.activeItems.filter { !$0.stage.isTerminal }.count
        case .attention: controller.attentionItems.count
        case .history, .search: 0
        case .upgrades: controller.upgrades.found.filter { $0.status == .found }.count
        }
    }
}
