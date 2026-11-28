import SwiftUI
import CrateCore

@main
struct CrateApp: App {
    @State private var controller = QueueController()

    var body: some Scene {
        WindowGroup("Crate") {
            RootView()
                .environment(controller)
                .frame(minWidth: 760, minHeight: 520)
                .task { await controller.bootstrap() }
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }

        Settings {
            SettingsView()
                .environment(controller)
        }
    }
}
