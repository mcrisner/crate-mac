import SwiftUI
import AppKit
import UserNotifications
import CrateCore

@main
struct CrateApp: App {
    @State private var controller = QueueController()
    @State private var updater = Updater()

    var body: some Scene {
        WindowGroup("Crate") {
            RootView()
                .environment(controller)
                .environment(updater)
                .sheet(item: $updater.found) { UpdateSheet(release: $0) }
                .alert(updater.alert ?? "", isPresented: Binding(get: { updater.alert != nil }, set: { if !$0 { updater.alert = nil } })) { Button("OK") {} }
                .frame(minWidth: 760, minHeight: 520)
                .task {
                    controller.onBatchFinished = { batch in Notifier.batchFinished(batch) }
                    Notifier.requestAuthorization()
                    Task { await updater.check(quiet: true) }
                    await controller.bootstrap()
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { Task { await updater.check(quiet: false) } }
            }
            CommandGroup(after: .newItem) {
                Button("Clear History…") { controller.askClearHistory = true }
                    .disabled(controller.history.isEmpty)
            }
        }

        Settings {
            SettingsView()
                .environment(controller)
                .environment(updater)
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

/// Checks GitHub for a newer Crate: quietly once a day at launch, or when
/// you choose Check for Updates.
@MainActor
@Observable
final class Updater {
    var found: UpdateCheck.Release?
    var alert: String?
    /// Last result, shown in Settings › Updates.
    var status: String?
    var checking = false

    /// Runs in the background on every launch (quiet: a popup only when
    /// there's a newer version), and from the menu or Settings.
    /// Newest release found, if newer than this one.
    var available: UpdateCheck.Release?

    func check(quiet: Bool, inline: Bool = false) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        do {
            let r = try await UpdateCheck.newer()
            available = r
            if let r {
                status = "Crate \(r.version) is available"
                if inline { return }
                if quiet, UserDefaults.standard.string(forKey: "skippedVersion") == r.version { return }
                found = r
            } else {
                status = "Crate is up to date"
                if !quiet && !inline { alert = "Crate \(UpdateCheck.currentVersion) is the newest version." }
            }
        } catch {
            status = "Couldn't check: \(error.localizedDescription)"
            if !quiet && !inline { alert = "Couldn't check for updates: \(error.localizedDescription)" }
        }
    }
}

extension UpdateCheck.Release: Identifiable { public var id: String { version } }

struct UpdateSheet: View {
    @Environment(\.dismiss) private var dismiss
    let release: UpdateCheck.Release

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Crate \(release.version) is available").font(.title3.weight(.semibold))
            Text("You have \(UpdateCheck.currentVersion).").foregroundStyle(.secondary)
            if !release.notes.isEmpty {
                ScrollView { Text(release.notes).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                    .frame(maxHeight: 180)
            }
            Text("To update: download the zip, quit Crate, and replace Crate in your Applications folder with the new one. Your library, settings and history are kept.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Skip This Version") { UserDefaults.standard.set(release.version, forKey: "skippedVersion"); dismiss() }
                Spacer()
                Button("Later") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Download") { NSWorkspace.shared.open(release.download ?? release.page); dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
