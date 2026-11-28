import Foundation
import CrateCore

// Headless runner for testing the pipeline: crate-cli <links…>
// Uses the same settings, index, staging, and library as the app.
@MainActor
func main() async {
    let text = CommandLine.arguments.dropFirst().joined(separator: "\n")
    let c = QueueController()
    await c.bootstrap()
    guard c.ready else {
        print("Not ready: missing \(c.missingRequired.map(\.id.title))"); exit(1)
    }
    print("Index: \(c.indexStatus)")
    c.add(text: text)
    var printed: [UUID: Int] = [:]
    while true {
        for item in c.items {
            let n = printed[item.id] ?? 0
            for line in item.log.dropFirst(n) { print("[\(item.link.source.label)] \(line)") }
            printed[item.id] = item.log.count
        }
        let busy = c.items.contains { $0.stage == .queued || $0.stage.isActive }
        let pendingBatch = c.batches.contains { $0.summary == nil }
        if !busy && !pendingBatch { break }
        try? await Task.sleep(for: .milliseconds(300))
    }
    for b in c.batches {
        print("\n## \(b.title): \(b.summary ?? "-")")
        for n in b.notes { print("   note: \(n)") }
    }
    for item in c.items {
        print("\n== \(item.title) — \(item.subtitle)\n   stage: \(item.stage.label)  quality: \(item.probe?.badge ?? "-")  flags: \(item.flags)\n   message: \(item.message ?? "-")\n   file: \(item.finalPath?.path ?? item.existingFile?.path ?? "-")")
    }
}
await main()
