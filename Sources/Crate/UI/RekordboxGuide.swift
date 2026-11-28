import SwiftUI
import AppKit
import CrateCore

/// Onboarding for the rekordbox XML handoff. Menu names were checked against
/// rekordbox 7.2.2's strings on this Mac.
struct RekordboxGuide: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Bring Crate playlists into rekordbox", systemImage: "music.note.list")
                .font(.title2.weight(.semibold))

            GroupBox("One-time setup") {
                VStack(alignment: .leading, spacing: 8) {
                    step(1, "Open rekordbox › Preferences › View › Layout, and turn on **rekordbox xml** in the tree view list.")
                    step(2, "Open Preferences › Advanced › Database. Under **rekordbox xml**, click Browse next to **Imported Library** and choose the file below.")
                    HStack {
                        Text(Paths.rekordboxXML.path).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        Spacer()
                        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Paths.rekordboxXML]) }
                            .disabled(!FileManager.default.fileExists(atPath: Paths.rekordboxXML.path))
                    }
                    .padding(.leading, 28)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }

            GroupBox("After each album or playlist") {
                VStack(alignment: .leading, spacing: 8) {
                    step(1, "In rekordbox's tree view, click the refresh button on the **rekordbox xml** node.")
                    step(2, "Open **Inbox**, right-click the new playlist (named with today's date), and choose **Import Playlist**.")
                    Text("Tracks that were already in your library are included, pointing at your existing files, so the playlist arrives complete.")
                        .font(.callout).foregroundStyle(.secondary).padding(.leading, 28)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }

            GroupBox("Single tracks") {
                Text("Single tracks don't go through the XML. Import the library folder in rekordbox (drag it onto Collection, or File › Import › Import Folder); rekordbox only adds files it doesn't already have.")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
            }

            HStack {
                Button("Reveal Library Folder") { NSWorkspace.shared.activateFileViewerSelecting([AppSettings.libraryFolder]) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 600)
    }

    private func step(_ n: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)").font(.callout.weight(.bold)).frame(width: 18, height: 18)
                .background(Color.accentColor.opacity(0.18), in: Circle())
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}
