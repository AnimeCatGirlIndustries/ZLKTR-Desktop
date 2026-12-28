import SwiftUI

/// The window (docs/spec/shell.md, The window): the tracks, and this computer with the devices
/// and the activity.
struct ContentView: View {
    private enum Part: String { case computer, tracks }

    /// The part last shown, which the window opens at again.
    @AppStorage("part") private var part = Part.computer

    var body: some View {
        TabView(selection: $part) {
            VSplitView {
                // Scrolls: the folders are as many as the person adds.
                ThisComputerView()
                    .frame(minHeight: 200, idealHeight: 400)
                    .layoutPriority(1)
                DevicesView()
                    .frame(minHeight: 140)
                ActivityView()
                    .frame(minHeight: 120)
            }
            .tabItem { Text("This Computer") }
            .tag(Part.computer)
            TracksView()
                .tabItem { Text("Tracks") }
                .tag(Part.tracks)
        }
        .frame(minWidth: 640, minHeight: 520)
    }
}

/// This computer: its name, the folders it serves, where it is announced, its pairing code.
struct ThisComputerView: View {
    @Environment(Engine.self) private var engine
    @State private var name = ""
    /// The name last posted from the field: one the application refused is not posted again.
    @State private var namePosted: String?
    @FocusState private var typingName: Bool
    @State private var choosingFolder = false

    var body: some View {
        Form {
            if !engine.this.unkept.isEmpty {
                Label("Settings: \(engine.this.unkept)", systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
            }
            TextField("Name", text: $name)
                .focused($typingName)
                .onSubmit { postName(asked: true) }
                // A field being typed in is the person's until they are done with it:
                // leaving it posts what was typed, and it then shows what is published.
                .onChange(of: engine.this.name, initial: true) { if !typingName { name = engine.this.name } }
                .onChange(of: typingName) {
                    if !typingName {
                        postName(asked: false)
                        name = engine.this.name
                    }
                }

            LabeledContent("Folders") {
                Button("Add Folder…") { choosingFolder = true }
            }
            .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder], allowsMultipleSelection: true) { chosen in
                guard case .success(let folders) = chosen else { return }
                for folder in folders { engine.post("add \(pathOf(folder))") }
            }
            .fileDialogConfirmationLabel("Add")
            ForEach(engine.roots) { root in
                LabeledContent {
                    HStack {
                        if root.standing == .away {
                            Text("Not connected").foregroundStyle(.secondary)
                        }
                        Text(root.scanning ? "Scanning, \(root.files.formatted())" : root.files.formatted())
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .help("Audio files found")
                        Text(root.folder)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(root.folder)
                        Button("Remove") { engine.post("remove \(root.uid)") }
                    }
                } label: {
                    Text(root.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Picker("Announce on", selection: announcedOn) {
                Text("Not announced").tag("")
                ForEach(engine.networks) { network in
                    Text("\(network.name) — \(network.address)").tag(network.name)
                }
                // The one asked for stays listed when this computer is not on it now.
                if !engine.this.interface.isEmpty, !engine.networks.contains(where: { $0.name == engine.this.interface }) {
                    Text("\(engine.this.interface) — not connected").tag(engine.this.interface)
                }
            }
            LabeledContent("") {
                Text(status)
                    .foregroundStyle(.secondary)
            }

            LabeledContent("Pairing code") {
                HStack {
                    if let code = engine.pairing.code {
                        Text(code)
                            .font(.body.monospacedDigit().weight(.semibold))
                            .textSelection(.enabled)
                        Text("\(engine.pairing.secondsLeft) s, \(engine.pairing.triesLeft) tries left")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("None shown")
                            .foregroundStyle(.secondary)
                    }
                    Button("Show Code") { engine.post("show_code") }
                    Button("Hide") { engine.post("hide_code") }
                }
            }
        }
        .formStyle(.grouped)
    }

    /// A folder's path as the system names it: the panel's ends with a slash.
    private func pathOf(_ folder: URL) -> String {
        let path = folder.path(percentEncoded: false)
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// The name typed, posted when it is not the one published. Return asks for it each
    /// time; leaving the field does not post again what was posted already.
    private func postName(asked: Bool) {
        guard name != engine.this.name, asked || name != namePosted else { return }
        namePosted = name
        engine.post("name \(name)")
    }

    private var announcedOn: Binding<String> {
        Binding(
            get: { engine.this.interface },
            set: { engine.post($0.isEmpty ? "announce" : "announce \($0)") }
        )
    }

    /// Where this computer is served and whether it is announced there, in words.
    private var status: String {
        let this = engine.this
        let serving: String
        if this.port == 0 {
            serving = "Not listening"
        } else {
            switch this.discovery {
            case .announced: serving = "Serving at \(this.address):\(this.port), and announced there"
            case .retrying: serving = "Serving on port \(this.port); the announcement is failing and is tried again (see Activity)"
            case .off: serving = "Serving on port \(this.port), not announced: controllers will not find this computer"
            }
        }
        return "\(serving) · \(engine.connections) connected"
    }
}

/// Each device heard or paired, and pairing with the one selected.
struct DevicesView: View {
    @Environment(Engine.self) private var engine
    @State private var selected: Device.ID?
    @State private var pairingWith: Device?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Devices").font(.headline)
                Spacer()
                Button("Pair…") { pairingWith = selectedDevice }
                    .disabled(selectedDevice?.address == nil || engine.pairing.outward)
            }
            Table(engine.devices, selection: $selected) {
                TableColumn("Device") { Text($0.name.isEmpty ? $0.uid : $0.name) }
                TableColumn("Kind", value: \.kind).width(80)
                TableColumn("Address") { Text($0.address ?? "") }
                TableColumn("Heard") { Text($0.heard ? "yes" : "no") }.width(60)
                TableColumn("Paired") { Text($0.paired ? "yes" : "no") }.width(60)
            }
        }
        .padding(16)
        .sheet(item: $pairingWith) { PairSheet(device: $0) }
    }

    private var selectedDevice: Device? {
        engine.devices.first { $0.uid == selected }
    }
}

/// The six digits another device shows, taken and posted.
struct PairSheet: View {
    let device: Device
    @Environment(Engine.self) private var engine
    @Environment(\.dismiss) private var dismiss
    @State private var digits = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pair with \(device.name.isEmpty ? device.uid : device.name)").font(.headline)
            Text("Ask the device to show its pairing code, then type the six digits here.")
                .fixedSize(horizontal: false, vertical: true)
            TextField("000000", text: $digits)
                .font(.title2.monospacedDigit())
                .frame(width: 120)
                .onSubmit(pair)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Pair", action: pair)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    private func pair() {
        engine.post("pair \(device.uid) \(digits)")
        dismiss()
    }
}

/// What the application said, as it said it, and each command it could not take.
struct ActivityView: View {
    @Environment(Engine.self) private var engine

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Activity").font(.headline)
            ScrollViewReader { scroll in
                List(engine.activity) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(line.number.map(String.init) ?? "")
                            .foregroundStyle(.secondary)
                            .frame(width: 44, alignment: .trailing)
                        Text(line.text)
                            .textSelection(.enabled)
                    }
                    .font(.callout.monospacedDigit())
                    .id(line.id)
                }
                .listStyle(.bordered)
                .alternatingRowBackgrounds()
                .onChange(of: engine.activity.last?.id) { _, last in
                    if let last { scroll.scrollTo(last, anchor: .bottom) }
                }
            }
        }
        .padding(16)
    }
}
