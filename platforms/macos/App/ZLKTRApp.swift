import AppKit
import SwiftUI

@main
struct ZLKTRApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("ZLKTR", id: "main") {
            ContentView()
                .environment(delegate.engine)
        }
        .defaultSize(width: 780, height: 680)
    }
}

/// The application's life follows the program's: started when it has launched, stopped in
/// order before it ends.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let engine = Engine()

    /// The program hosts the project's tests, which the scheme says by ZLKTR_HOSTS_TESTS.
    static let hostsTests = ProcessInfo.processInfo.environment["ZLKTR_HOSTS_TESTS"] != nil

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Hosting tests it starts nothing: a test opens the application itself, with files of
        // its own.
        guard !AppDelegate.hostsTests else { return }
        // Its files: where the environment's ZLKTR_DATA names, as the headless program's
        // are, so that a build being tried keeps its own; else the person's.
        let data = ProcessInfo.processInfo.environment["ZLKTR_DATA"].map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? URL.applicationSupportDirectory.appending(path: "ZLKTR", directoryHint: .isDirectory)
        if let why = engine.open(data: data) {
            let alert = NSAlert()
            alert.messageText = "ZLKTR could not start"
            alert.informativeText = why
            alert.runModal()
            NSApp.terminate(nil)
        } else if ProcessInfo.processInfo.environment["ZLKTR_TRACE"] != nil {
            engine.post("trace on")
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine.close()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
