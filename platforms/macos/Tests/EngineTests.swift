import IOKit.pwr_mgt
import Network
import SwiftUI
import XCTest
@testable import ZLKTR

/// The program's side of the library, over an application of the test's own: files in a
/// temporary directory, loopback only, any free port, no discovery.
@MainActor
final class EngineTests: XCTestCase {
    private var data: URL!

    override func setUp() async throws {
        data = FileManager.default.temporaryDirectory.appending(path: "zlktr-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try "uid = 00000000000000d0\nport = 0\ninterface =\n".write(to: data.appending(path: "desktop.conf"), atomically: true, encoding: .utf8)
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: data)
    }

    func testTheProgramHostingTheTestsStartedNothing() {
        // were the program's own application open, this one would be refused
        let engine = Engine()
        XCTAssertNil(engine.open(data: data, loopback: true))
        engine.close()
    }

    func testACommandChangesWhatIsPublishedAndWhatIsKeptOutlastsTheApplication() async throws {
        let engine = Engine()
        XCTAssertNil(engine.open(data: data, loopback: true))
        // closing twice does nothing: this one covers a wait that throws
        defer { engine.close() }
        try await until("listening") { engine.this.port != 0 }
        let uid = engine.this.uid
        XCTAssertEqual(uid.count, 16)
        XCTAssertEqual(engine.this.discovery, .off)
        XCTAssertTrue(engine.roots.isEmpty)

        engine.post("name Booth")
        try await until("the name published") { engine.this.name == "Booth" }
        try await until("the name said") { engine.activity.contains { $0.text == "name is \"Booth\"" && $0.number != nil } }

        let music = data.appending(path: "Music", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: false)
        engine.post("add \(music.path(percentEncoded: false))")
        try await until("the folder served") { engine.roots.first.map { $0.standing == .served && !$0.scanning } ?? false }
        let root = engine.roots[0]
        XCTAssertEqual(root.name, "Music")
        XCTAssertEqual(root.uid.count, 16)

        engine.close()
        let again = Engine()
        XCTAssertNil(again.open(data: data, loopback: true))
        defer { again.close() }
        try await until("read again") { !again.this.uid.isEmpty }
        XCTAssertEqual(again.this.uid, uid)
        XCTAssertEqual(again.this.name, "Booth")
        try await until("the folder served again") { again.roots == [root] }
        again.post("remove \(root.uid)")
        try await until("the folder removed") { again.roots.isEmpty }
    }

    func testAFoldersFilesAreReadAWindowAtATimeInTheOrderAskedFor() async throws {
        let music = data.appending(path: "Music", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: false)
        for i in 0..<300 { try Data().write(to: music.appending(path: "\(i).wav")) }
        let engine = Engine()
        XCTAssertNil(engine.open(data: data, loopback: true))
        defer { engine.close() }
        engine.post("add \(music.path(percentEncoded: false))")
        try await until("the files found") { engine.files.count == 300 && engine.roots.first?.scanning == false }
        XCTAssertEqual(engine.roots[0].files, 300)
        XCTAssertTrue(engine.files.rows.isEmpty)

        engine.post("sort file down")
        engine.post("rows 200")
        try await until("the window") { engine.files.first == 200 && engine.files.rows.count == 100 }
        XCTAssertEqual(engine.files.column, "file")
        XCTAssertTrue(engine.files.down)
        // by number, as a person reads names
        XCTAssertEqual(engine.files.file(at: 299)?.file, "0.wav")
        XCTAssertEqual(engine.files.file(at: 200)?.file, "99.wav")
        XCTAssertNil(engine.files.file(at: 199))
        XCTAssertEqual(engine.files.file(at: 299)?.folder, "Music")
        XCTAssertEqual(engine.files.file(at: 299)?.refusal.isEmpty, false)
    }

    func testTheTableDrawsTheFilesItIsScrolledTo() async throws {
        let music = data.appending(path: "Music", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: music, withIntermediateDirectories: false)
        for i in 0..<300 { try Data().write(to: music.appending(path: "\(i).wav")) }
        let engine = Engine()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: TracksView().environment(engine))
        // drawn before the application is started, as the program's own window is
        window.layoutIfNeeded()
        defer { window.close() }
        XCTAssertNil(engine.open(data: data, loopback: true))
        defer { engine.close() }
        engine.post("add \(music.path(percentEncoded: false))")

        func tableIn(_ view: NSView) -> NSTableView? {
            view as? NSTableView ?? view.subviews.lazy.compactMap(tableIn).first
        }
        let table = try XCTUnwrap(tableIn(window.contentView!))
        func drawn(_ row: Int) -> String? {
            window.layoutIfNeeded()
            return (table.view(atColumn: table.column(withIdentifier: .init("title")), row: row, makeIfNecessary: false) as? NSTableCellView)?.textField?.stringValue
        }
        try await until("the first row drawn") { table.numberOfRows == 300 && drawn(0) == "0.wav" }
        table.scrollRowToVisible(299)
        try await until("the last row drawn") { drawn(299) == "299.wav" }
        // the order a person asks for by a column's head
        table.sortDescriptors = [NSSortDescriptor(key: "title", ascending: false)]
        try await until("the order turned") { drawn(299) == "0.wav" }
    }

    func testTheColumnsAreTheLibrarysInItsOrder() async throws {
        let engine = Engine()
        XCTAssertNil(engine.open(data: data, loopback: true))
        defer { engine.close() }
        for column in Files.columns.reversed() {
            engine.post("sort \(column)")
            try await until(column) { engine.files.column == column }
        }
        XCTAssertNil(engine.activity.first { $0.number == nil })
    }

    func testTheWindowAskedForHasTheRowsOnScreen() {
        XCTAssertEqual(Files.windowStart(showing: 0..<30, of: 5000, asked: nil), 0)
        // held while every row on screen is in it, else asked for with them in its middle
        XCTAssertEqual(Files.windowStart(showing: 98..<128, of: 5000, asked: 0), 0)
        XCTAssertEqual(Files.windowStart(showing: 99..<129, of: 5000, asked: 0), 50)
        XCTAssertEqual(Files.windowStart(showing: 49..<79, of: 5000, asked: 50), 0)
        XCTAssertEqual(Files.windowStart(showing: 4980..<5010, of: 5000, asked: 4880), 4880)
    }

    func testIdleSleepIsHeldOffWhileADeviceIsConnected() async throws {
        // as the system has it, for this process
        func held() -> Bool {
            var all: Unmanaged<CFDictionary>?
            guard IOPMCopyAssertionsByProcess(&all) == kIOReturnSuccess, let all = all?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return false }
            return (all[NSNumber(value: ProcessInfo.processInfo.processIdentifier)] ?? []).contains {
                $0[kIOPMAssertionNameKey] as? String == "A device is connected to this computer's music" && $0[kIOPMAssertionTypeKey] as? String == kIOPMAssertPreventUserIdleSystemSleep
            }
        }
        let engine = Engine()
        XCTAssertNil(engine.open(data: data, loopback: true))
        defer { engine.close() }
        try await until("listening") { engine.this.port != 0 }
        XCTAssertFalse(held())
        for stops in [false, true] {
            let device = NWConnection(host: "127.0.0.1", port: .init(rawValue: engine.this.port)!, using: .tcp)
            device.start(queue: .global())
            try await until("connected") { engine.connections == 1 }
            try await until("held") { held() }
            if stops { engine.close() }
            device.cancel()
            try await until("let go") { !held() }
        }
    }

    func testWhyNothingIsKeptIsShown() async throws {
        try "port = 0\ninterface =\n".write(to: data.appending(path: "desktop.conf"), atomically: true, encoding: .utf8)
        let engine = Engine()
        XCTAssertNil(engine.open(data: data, loopback: true))
        defer { engine.close() }
        try await until("why") { engine.this.unkept.hasPrefix("desktop.conf has no uid line") }
    }

    func testALineThatIsNoCommandIsShownWithWhy() {
        let engine = Engine()
        XCTAssertNil(engine.open(data: data, loopback: true))
        defer { engine.close() }
        engine.post("dance")
        XCTAssertEqual(engine.activity.last?.text, "refused dance: no such command")
        XCTAssertNil(engine.activity.last?.number)
    }

    func testOneApplicationAProcess() {
        let engine = Engine()
        XCTAssertNil(engine.open(data: data, loopback: true))
        defer { engine.close() }
        XCTAssertEqual(Engine().open(data: data, loopback: true), "the application is already open")
    }

    func testADevicesUidIsTheLibrarysText() {
        var c = ZlDevice()
        withUnsafeMutableBytes(of: &c.uid) { $0.copyBytes(from: "00000000000000a7".utf8) }
        let device = Device(c)
        XCTAssertEqual(device.uid, "00000000000000a7")
        XCTAssertEqual(device.id, device.uid)
    }

    /// Waits, letting the main queue run, until `holds`; fails after five seconds.
    private func until(_ what: String, _ holds: () -> Bool) async throws {
        for _ in 0..<1000 {
            if holds() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out waiting for \(what)")
    }
}
