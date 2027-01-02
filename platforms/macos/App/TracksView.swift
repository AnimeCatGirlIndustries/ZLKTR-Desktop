import AppKit
import SwiftUI

/// The folders' audio files (docs/contracts/shells.md#the-macos-shell): how many, the scan's controls,
/// and the table.
struct TracksView: View {
    @Environment(Engine.self) private var engine

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Tracks").font(.headline)
                Text(status).foregroundStyle(.secondary)
                Spacer()
                Button("Scan") { engine.post("scan") }
                    .help("Read what is new or changed in every folder")
                Button("Read All Again") { engine.post("rescan") }
                    .help("Read every file of every folder again")
                Button("Stop") { engine.post("stop_scan") }
                    .disabled(!scanning)
            }
            FilesTable(files: engine.files) { engine.post($0) }
        }
        .padding(16)
    }

    private var scanning: Bool { engine.roots.contains(where: \.scanning) }

    private var status: String {
        if engine.roots.isEmpty { return "No folder added: add one under This Computer" }
        let count = engine.files.count == 1 ? "1 track" : "\(engine.files.count.formatted()) tracks"
        return scanning ? "\(count), scanning…" : count
    }
}

/// The table: AppKit's, which asks for the rows it draws and no others, so the application is
/// asked for the window of them on screen and the list may be of any length.
private struct FilesTable: NSViewRepresentable {
    let files: Files
    let post: (String) -> Bool

    /// A column, by the name `sort` takes. `refusal` is one no list is ordered by.
    struct Column {
        let name: String
        let title: String
        let width: CGFloat
        var trailing = false
        let text: (File) -> String
    }

    static let columns: [Column] = [
        Column(name: "title", title: "Title", width: 200) { $0.title },
        Column(name: "artist", title: "Artist", width: 140) { $0.artist },
        Column(name: "album", title: "Album", width: 140) { $0.album },
        Column(name: "tempo", title: "BPM", width: 60, trailing: true) { $0.tempo.map { $0.formatted(.number.precision(.fractionLength(2))) } ?? "" },
        Column(name: "rating", title: "Rating", width: 60) { String(repeating: "★", count: $0.rating) },
        Column(name: "length", title: "Length", width: 60, trailing: true) { $0.length.map { Duration.milliseconds($0).formatted(.time(pattern: .minuteSecond)) } ?? "" },
        Column(name: "refusal", title: "Not Played", width: 110) { $0.refusal.replacingOccurrences(of: "_", with: " ") },
        Column(name: "format", title: "Format", width: 55) { $0.format.uppercased() },
        Column(name: "rate", title: "Rate", width: 65, trailing: true) { $0.rate.map { "\($0.formatted()) Hz" } ?? "" },
        Column(name: "bits", title: "Bits", width: 40, trailing: true) { $0.bits.map(String.init) ?? "" },
        Column(name: "file", title: "File", width: 160) { $0.file },
        Column(name: "folder", title: "Folder", width: 200) { $0.folder },
    ]

    func makeCoordinator() -> Coordinator { Coordinator(post: post) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.style = .inset
        table.usesAlternatingRowBackgroundColors = true
        table.selectionHighlightStyle = .none
        table.columnAutoresizingStyle = .noColumnAutoresizing
        for column in Self.columns {
            let made = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.name))
            made.title = column.title
            made.width = column.width
            made.headerCell.alignment = column.trailing ? .right : .left
            if column.name != "refusal" { made.sortDescriptorPrototype = NSSortDescriptor(key: column.name, ascending: true) }
            table.addTableColumn(made)
        }
        // its widths and order are the person's, kept by the system; a test's are nobody's
        if !AppDelegate.hostsTests {
            table.autosaveName = "Tracks"
            table.autosaveTableColumns = true
        }
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder
        context.coordinator.watch(table, in: scroll)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.show(files)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private let post: (String) -> Bool
        private weak var table: NSTableView?
        private var files = Files()
        /// The first row last asked for.
        private var asked: Int?
        /// The order shown is being set from what is published: it is no person's asking.
        private var ordering = false

        init(post: @escaping (String) -> Bool) { self.post = post }

        func watch(_ table: NSTableView, in scroll: NSScrollView) {
            self.table = table
            scroll.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        }

        @objc private func moved(_: Notification) { ask() }

        func show(_ files: Files) {
            guard let table, files != self.files || asked == nil else { return }
            let before = self.files
            self.files = files
            if before.count != files.count { table.noteNumberOfRowsChanged() }
            let shown = table.sortDescriptors.first
            if shown?.key != files.column || shown?.ascending != !files.down {
                ordering = true
                table.sortDescriptors = [NSSortDescriptor(key: files.column, ascending: !files.down)]
                ordering = false
            }
            // every row that has views, those the system made ahead of a scroll among them
            var rows = IndexSet()
            table.enumerateAvailableRowViews { _, row in rows.insert(row) }
            table.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
            ask()
        }

        /// The window that has the rows on screen, with as many before them as after, asked for
        /// when the one held does not have them all.
        private func ask() {
            // the view may be drawn before the application is started: there are no files then
            guard files.count > 0, let table, let rows = Range(table.rows(in: table.visibleRect)) else { return }
            let first = Files.windowStart(showing: rows, of: files.count, asked: asked)
            if first != asked, post("rows \(first)") { asked = first }
        }

        func numberOfRows(in _: NSTableView) -> Int { files.count }

        func tableView(_ table: NSTableView, sortDescriptorsDidChange _: [NSSortDescriptor]) {
            guard !ordering, let order = table.sortDescriptors.first, let column = order.key else { return }
            _ = post(order.ascending ? "sort \(column)" : "sort \(column) down")
        }

        func tableView(_ table: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let id = tableColumn?.identifier, let column = FilesTable.columns.first(where: { $0.name == id.rawValue }) else { return nil }
            let cell = table.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? Self.cell(id, column)
            // a row of a window not yet here is drawn empty until it is
            let file = files.file(at: row)
            cell.textField?.stringValue = file.map(column.text) ?? ""
            cell.textField?.textColor = file?.refusal.isEmpty == false ? .secondaryLabelColor : .labelColor
            cell.toolTip = cell.textField?.stringValue
            return cell
        }

        private static func cell(_ id: NSUserInterfaceItemIdentifier, _ column: Column) -> NSTableCellView {
            let cell = NSTableCellView()
            cell.identifier = id
            let field = NSTextField(labelWithString: "")
            field.lineBreakMode = .byTruncatingTail
            field.alignment = column.trailing ? .right : .left
            field.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(field)
            cell.textField = field
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }
    }
}
