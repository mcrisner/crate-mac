import SwiftUI
import CrateCore

enum SidebarItem: String, Hashable, CaseIterable, Identifiable {
    case queue, attention, history
    var id: String { rawValue }
    var title: String { switch self { case .queue: "Queue"; case .attention: "Needs attention"; case .history: "History" } }
    var symbol: String { switch self { case .queue: "tray.and.arrow.down"; case .attention: "exclamationmark.triangle"; case .history: "clock" } }
}

struct RootView: View {
    @Environment(QueueController.self) private var controller
    @State private var selection: SidebarItem? = .queue
    @State private var showSetup = false

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(SidebarItem.allCases) { item in
                    Label(item.title, systemImage: item.symbol)
                        .badge(badge(for: item))
                        .tag(item)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
            .safeAreaInset(edge: .bottom) {
                Text([controller.indexStatus, controller.fingerprintStatus].compactMap { $0 }.joined(separator: "\n"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        } detail: {
            switch selection ?? .queue {
            case .queue: QueueScreen()
            case .attention: AttentionScreen()
            case .history: HistoryScreen()
            }
        }
        .sheet(isPresented: $showSetup) { SetupView().environment(controller) }
        .onChange(of: controller.dependencies.map(\.found)) { _, _ in
            if !controller.missingRequired.isEmpty { showSetup = true }
        }
    }

    private func badge(for item: SidebarItem) -> Int {
        switch item {
        case .queue: controller.activeItems.filter { !$0.stage.isTerminal }.count
        case .attention: controller.attentionItems.count
        case .history: 0
        }
    }
}
