import Foundation
import Observation
import os

/// The application, as the program sees it (docs/contracts/shells.md#the-macos-shell): started
/// and stopped, asked by a command's line of text, and read as what it last published and
/// said. It decides nothing: every rule is the application's, in the library.
///
/// One a process, as the library is.
@MainActor @Observable
final class Engine {
    private(set) var this = This()
    private(set) var connections = 0
    private(set) var roots: [Root] = []
    private(set) var files = Files()
    private(set) var devices: [Device] = []
    private(set) var networks: [Network] = []
    /// What the application said, and each command it could not take, oldest first.
    private(set) var activity: [Activity] = []

    /// The lines kept to show; older ones are let go.
    static let activityMost = 1000

    @ObservationIgnored private static weak var open: Engine?
    @ObservationIgnored private var lines = 0
    /// Held while a device is connected: the system neither sleeps for want of use nor slows
    /// this program down.
    @ObservationIgnored private var awake: (any NSObjectProtocol)?
    /// Where the files' window is copied to at each read.
    @ObservationIgnored private var fileRows = [ZlFile](repeating: ZlFile(), count: Files.windowMost)

    /// Starts the application with its files in `data`. Nil when it started; else why it
    /// did not, in words to show. With `loopback` it listens on this computer alone.
    func open(data: URL, loopback: Bool = false) -> String? {
        let path = Array(data.path(percentEncoded: false).utf8)
        let why = path.withUnsafeBufferPointer { bytes in
            bytes.withMemoryRebound(to: CChar.self) { zl_open($0.baseAddress, $0.count, loopback, woke) }
        }
        if let why { return String(cString: why) }
        Engine.open = self
        refresh()
        return nil
    }

    /// Stops the application in order. What was last read stays to be shown.
    func close() {
        guard Engine.open === self else { return }
        Engine.open = nil
        zl_close()
        stayAwake(false)
    }

    /// A command, as its line (docs/contracts/application.md#commands). One the application could not take is
    /// shown where what it says is shown, and false.
    @discardableResult
    func post(_ line: String) -> Bool {
        let bytes = Array(line.utf8)
        let why = bytes.withUnsafeBufferPointer { bytes in
            bytes.withMemoryRebound(to: CChar.self) { zl_post($0.baseAddress, $0.count) }
        }
        if let why { say(nil, "refused \(line): \(String(cString: why))") }
        return why == nil
    }

    /// Reads each section and takes each event. A section that met a write keeps what was
    /// read before, and is read again at once.
    private func refresh() {
        var again = false
        var this = ZlThis()
        if zl_read_this(&this) { self.this = This(this) } else { again = true }
        var connections: UInt8 = 0
        if zl_read_connections(&connections) {
            self.connections = Int(connections)
            stayAwake(connections != 0)
        } else { again = true }

        var roots = [ZlRoot](repeating: ZlRoot(), count: Int(ZL_ROOTS_MOST))
        var count = zl_read_roots(&roots)
        if count >= 0 { self.roots = roots.prefix(Int(count)).map(Root.init) } else { again = true }
        var files = ZlFiles()
        if zl_read_files(&files, &fileRows) {
            let read = Files(files, fileRows)
            if read != self.files { self.files = read }
        } else { again = true }
        var devices = [ZlDevice](repeating: ZlDevice(), count: Int(ZL_DEVICES_MOST))
        count = zl_read_devices(&devices)
        if count >= 0 { self.devices = devices.prefix(Int(count)).map(Device.init) } else { again = true }
        var networks = [ZlNetwork](repeating: ZlNetwork(), count: Int(ZL_NETWORKS_MOST))
        count = zl_read_networks(&networks)
        if count >= 0 { self.networks = networks.prefix(Int(count)).map(Network.init) } else { again = true }

        var event = ZlEvent()
        while zl_take_event(&event) { say(event.number, text(event.text, event.len)) }

        if again { woke() }
    }

    private func stayAwake(_ hold: Bool) {
        if hold, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "A device is connected to this computer's music")
        } else if !hold, let held = awake {
            ProcessInfo.processInfo.endActivity(held)
            awake = nil
        }
    }

    private func say(_ number: UInt32?, _ text: String) {
        lines += 1
        activity.append(Activity(id: lines, number: number, text: text))
        if activity.count > Engine.activityMost { activity.removeFirst(activity.count - Engine.activityMost) }
    }

    /// A read is queued and has not begun.
    private static let readQueued = OSAllocatedUnfairLock(initialState: false)

    /// The library's wake, from any thread: the open application is read on the main one.
    /// One read is queued at a time; a wake that finds one waiting adds nothing.
    private static let woke: ZlWake = {
        let queued = readQueued.withLock { queued in
            defer { queued = true }
            return queued
        }
        if queued { return }
        DispatchQueue.main.async {
            readQueued.withLock { $0 = false }
            MainActor.assumeIsolated { Engine.open?.refresh() }
        }
    }

    private var woke: ZlWake { Engine.woke }
}
