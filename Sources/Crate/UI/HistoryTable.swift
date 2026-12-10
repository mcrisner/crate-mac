import SwiftUI
import AppKit
import CrateCore

/// A plain AppKit table. SwiftUI's Table animates every row to its new place
/// when the sort changes, which is slow with hundreds of rows; this reloads.
struct HistoryTable: NSViewRepresentable {
    let rows: [HistoryEntry]
    @Binding var sort: HistorySort
    let reveal: ([HistoryEntry]) -> Void

    static let columns: [(HistorySort.Column, String, CGFloat, CGFloat)] = [
        (.title, "Title", 110, 240), (.artist, "Artist", 90, 200), (.source, "Downloaded From", 90, 160),
        (.quality, "Quality", 60, 95), (.result, "Result", 70, 120), (.date, "Date", 110, 150),
    ]

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let t = NSTableView()
        t.style = .inset
        t.usesAlternatingRowBackgroundColors = true
        t.allowsMultipleSelection = true
        t.allowsColumnReordering = false
        t.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        t.rowHeight = 24
        for (c, name, min, width) in Self.columns {
            let col = NSTableColumn(identifier: .init(c.rawValue))
            col.title = name
            col.minWidth = min
            col.width = width
            col.sortDescriptorPrototype = NSSortDescriptor(key: c.rawValue, ascending: c != .date)
            t.addTableColumn(col)
        }
        t.sortDescriptors = [NSSortDescriptor(key: sort.column.rawValue, ascending: sort.ascending)]
        t.dataSource = context.coordinator
        t.delegate = context.coordinator
        t.target = context.coordinator
        t.doubleAction = #selector(Coordinator.doubleClicked)
        let menu = NSMenu()
        menu.delegate = context.coordinator
        t.menu = menu
        context.coordinator.table = t
        let s = NSScrollView()
        s.documentView = t
        s.hasVerticalScroller = true
        s.drawsBackground = false
        t.backgroundColor = .clear
        return s
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.update(self)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 520, height: 320))
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        var parent: HistoryTable
        weak var table: NSTableView?
        private var shown: [HistoryEntry] = []
        private var input: [HistoryEntry] = []
        private var applied: HistorySort?

        init(_ p: HistoryTable) { parent = p }

        func update(_ p: HistoryTable) {
            parent = p
            let same = p.rows.count == input.count && zip(p.rows, input).allSatisfy { $0.id == $1.id && $0.date == $1.date && $0.path == $1.path && $0.stage == $1.stage }
            guard !same || applied != p.sort else { return }
            show(p.rows, p.sort)
        }

        private func show(_ rows: [HistoryEntry], _ sort: HistorySort) {
            let picked = Set((table?.selectedRowIndexes ?? []).compactMap { $0 < shown.count ? shown[$0].id : nil })
            input = rows
            applied = sort
            shown = sort.sorted(rows)
            table?.reloadData()
            if !picked.isEmpty {
                table?.selectRowIndexes(IndexSet(shown.indices.filter { picked.contains(shown[$0].id) }), byExtendingSelection: false)
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

        func tableView(_ t: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
            guard let d = t.sortDescriptors.first, let k = d.key, let c = HistorySort.Column(rawValue: k) else { return }
            let s = HistorySort(c, ascending: d.ascending)
            guard s != applied else { return }
            show(input, s)
            t.scrollRowToVisible(0)
            parent.sort = s
        }

        func tableView(_ t: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
            guard let column, let c = HistorySort.Column(rawValue: column.identifier.rawValue), row < shown.count else { return nil }
            let cell = t.makeView(withIdentifier: column.identifier, owner: nil) as? NSTableCellView ?? Self.cell(column.identifier, digits: c == .date || c == .quality)
            let e = shown[row]
            let text: String
            switch c {
            case .title: text = e.title
            case .artist: text = e.artist
            case .source: text = e.sourceName
            case .quality: text = e.quality ?? "–"
            case .result: text = e.resultName
            case .date: text = HistoryScreen.short(e.date)
            }
            cell.textField?.stringValue = text
            cell.toolTip = text
            return cell
        }

        private static func cell(_ id: NSUserInterfaceItemIdentifier, digits: Bool) -> NSTableCellView {
            let v = NSTableCellView()
            v.identifier = id
            let l = NSTextField(labelWithString: "")
            l.lineBreakMode = .byTruncatingTail
            l.font = digits ? .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular) : .systemFont(ofSize: NSFont.systemFontSize)
            l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            l.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(l)
            v.textField = l
            NSLayoutConstraint.activate([
                l.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 2),
                l.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -2),
                l.centerYAnchor.constraint(equalTo: v.centerYAnchor),
            ])
            return v
        }

        private var target: [HistoryEntry] {
            guard let t = table else { return [] }
            let r = t.clickedRow
            let idx = r >= 0 && !t.selectedRowIndexes.contains(r) ? IndexSet(integer: r) : t.selectedRowIndexes
            return idx.compactMap { $0 < shown.count ? shown[$0] : nil }
        }

        @objc func doubleClicked() {
            // Not on a header.
            guard let r = table?.clickedRow, r >= 0 else { return }
            parent.reveal(target)
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            let picked = target
            guard !picked.isEmpty else { return }
            menu.autoenablesItems = false
            let a = menu.addItem(withTitle: "Reveal in Finder", action: #selector(revealPicked), keyEquivalent: "")
            a.isEnabled = picked.contains { $0.path != nil }
            let b = menu.addItem(withTitle: picked.count == 1 ? "Copy Source Link" : "Copy Source Links", action: #selector(copyPicked), keyEquivalent: "")
            a.target = self
            b.target = self
        }

        @objc private func revealPicked() { parent.reveal(target) }
        @objc private func copyPicked() { Crate.copy(target.map(\.sourceURL).joined(separator: "\n")) }
    }
}
