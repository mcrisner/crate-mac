import SwiftUI
import UserNotifications
import CrateCore

@main
struct CrateApp: App {
    @State private var controller = QueueController()

    var body: some Scene {
        WindowGroup("Crate") {
            RootView()
                .environment(controller)
                .frame(minWidth: 760, minHeight: 520)
                .task {
                    controller.onBatchFinished = { batch in Notifier.batchFinished(batch) }
                    Notifier.requestAuthorization()
                    await controller.bootstrap()
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .newItem) {
                Button("Clear History…") { controller.askClearHistory = true }
                    .disabled(controller.history.isEmpty)
            }
        }

        Settings {
            SettingsView()
                .environment(controller)
        }
    }
}

@MainActor
enum Notifier {
    static func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func batchFinished(_ batch: Batch) {
        let content = UNMutableNotificationContent()
        content.title = batch.title
        content.body = batch.summary ?? "Finished"
        content.sound = .default
        let req = UNNotificationRequest(identifier: batch.id.uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}
