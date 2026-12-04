import SwiftUI
import AppKit
import UserNotifications
import CrateCore
import Sparkle

@main
struct CrateApp: App {
    @State private var controller = QueueController()
    @State private var updater = Updater()

    var body: some Scene {
        WindowGroup("Crate") {
            RootView()
                .environment(controller)
                .environment(updater)
                .frame(minWidth: 760, minHeight: 520)
                .task {
                    controller.onBatchFinished = { batch in Notifier.batchFinished(batch) }
                    Notifier.requestAuthorization()
                    updater.checkInBackground()
                    InstallDisk.ejectIfOpen()
                    await controller.bootstrap()
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updater.checkWithWindow() }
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

/// In-app updates through Sparkle: it reads the appcast published with each
/// GitHub release, checks the update's EdDSA signature, then downloads it,
/// swaps the app in place and relaunches.
@MainActor
@Observable
final class Updater: NSObject, SPUUpdaterDelegate {
    @ObservationIgnored private var sparkle: SPUStandardUpdaterController!
    /// Last result, shown in Settings › Updates.
    var status: String?
    var checking = false
    /// Version of a newer release, when one was found.
    var available: String?

    override init() {
        super.init()
        sparkle = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
    }

    /// On every launch: Sparkle's update window appears only when there's a
    /// newer version (and not one you chose to skip).
    func checkInBackground() {
        guard sparkle.updater.canCheckForUpdates else { return }
        sparkle.updater.checkForUpdatesInBackground()
    }

    /// The menu item and the Install button: Sparkle's window, which also says
    /// when you're up to date.
    /// With Settings open, Check for Updates answers in its Updates row
    /// instead, so no "up to date" popup takes the focus from Settings.
    func checkWithWindow() {
        if settingsOpen { checkInline() } else { sparkle.checkForUpdates(nil) }
    }

    /// Install: Sparkle's window, which downloads, swaps and relaunches.
    func install() { sparkle.checkForUpdates(nil) }

    private var settingsOpen: Bool {
        NSApp.windows.contains { $0.isVisible && (($0.identifier?.rawValue.contains("Settings") ?? false) || $0.title.hasSuffix("Settings")) }
    }

    /// Settings' Check for Updates: answers in the Updates row, no window.
    func checkInline() {
        guard !checking, sparkle.updater.canCheckForUpdates else { return }
        checking = true
        sparkle.updater.checkForUpdateInformation()
    }

    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let v = item.displayVersionString
        MainActor.assumeIsolated { available = v; status = "Crate \(v) is available" }
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        MainActor.assumeIsolated { available = nil; status = "Crate is up to date" }
    }

    nonisolated func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        let e = error as NSError?
        MainActor.assumeIsolated {
            checking = false
            if let e, e.domain == SUSparkleErrorDomain, e.code != Int(SUError.noUpdateError.rawValue),
               e.code != Int(SUError.installationCanceledError.rawValue) {
                status = "Couldn't check: \(e.localizedDescription)"
            }
        }
    }
}

/// After you drag Crate into Applications and open it, the install disk
/// (and its Finder window) goes away by itself.
enum InstallDisk {
    static func ejectIfOpen() {
        guard Bundle.main.bundlePath.hasPrefix("/Applications/") else { return }
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            for v in fm.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? [] {
                guard v.path.hasPrefix("/Volumes/Crate"),
                      fm.fileExists(atPath: v.appendingPathComponent("Crate.app").path),
                      (try? fm.destinationOfSymbolicLink(atPath: v.appendingPathComponent("Applications").path)) == "/Applications"
                else { continue }
                try? NSWorkspace.shared.unmountAndEjectDevice(at: v)
            }
        }
    }
}
