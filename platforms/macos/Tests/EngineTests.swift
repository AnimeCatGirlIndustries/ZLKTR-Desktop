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
        try await until("the folder served") { engine.roots.first?.standing == .served }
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

    func testAWrongLineOfTheSettingsIsShownForAsLongAsItIsThere() async throws {
        try "uid = 00000000000000d0\nport = 0\ninterface =\nnonsense\n".write(to: data.appending(path: "desktop.conf"), atomically: true, encoding: .utf8)
        let engine = Engine()
        XCTAssertNil(engine.open(data: data, loopback: true))
        defer { engine.close() }
        try await until("the line named") { engine.this.unkept.hasPrefix("line 4 of desktop.conf is no setting") }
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

    func testShowingACodePublishesIt() async throws {
        let engine = Engine()
        XCTAssertNil(engine.open(data: data, loopback: true))
        defer { engine.close() }
        engine.post("show_code")
        try await until("the code shown") { engine.pairing.code?.count == 6 }
        engine.post("hide_code")
        try await until("the code withdrawn") { engine.pairing.code == nil }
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
