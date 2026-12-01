import AppKit
import Synchronization

/// Every NSWorkspace call Pilcrow makes to open, reveal, relaunch or look up an app: the
/// terminal lookup and handoff for a send, Show in Finder, System Settings and the relaunch
/// after Screen Recording access. In a test process none of them reach NSWorkspace. Each is
/// refused and reported to `refusal`, which by default stops the test run, so a test that
/// forgets its stand-in fails instead of launching anything. The shipped app never loads
/// XCTest and always takes the live path. Accessibility display preferences are read directly.
enum Workspace {
    struct Refused: LocalizedError {
        let call: String
        var errorDescription: String? { "Tests can't reach NSWorkspace (\(call))" }
    }

    static let isTesting = NSClassFromString("XCTestCase") != nil

    private static let handler = Mutex<@Sendable (String) -> Void>({ call in
        preconditionFailure("A test reached NSWorkspace through \(call). Give it a stand-in.")
    })

    /// Runs with the refused call's name. Only a test that checks the guard replaces it.
    static var refusal: @Sendable (String) -> Void {
        get { handler.withLock { $0 } }
        set { handler.withLock { $0 = newValue } }
    }

    private static func allows(_ call: String) -> Bool {
        guard isTesting else { return true }
        refusal(call)
        return false
    }

    static func application(toOpen url: URL) -> URL? {
        guard allows("urlForApplication(toOpen:)") else { return nil }
        return NSWorkspace.shared.urlForApplication(toOpen: url)
    }

    static func application(withBundleIdentifier identifier: String) -> URL? {
        guard allows("urlForApplication(withBundleIdentifier:)") else { return nil }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)
    }

    /// Hands a send script to its terminal.
    @MainActor
    static func open(_ url: URL, withApplicationAt application: URL) async throws {
        guard allows("open(_:withApplicationAt:)") else { throw Refused(call: "open(_:withApplicationAt:)") }
        _ = try await NSWorkspace.shared.open([url], withApplicationAt: application,
                                              configuration: NSWorkspace.OpenConfiguration())
    }

    /// A System Settings pane.
    static func open(_ url: URL) {
        guard allows("open(_:)") else { return }
        NSWorkspace.shared.open(url)
    }

    static func reveal(_ url: URL) {
        guard allows("activateFileViewerSelecting(_:)") else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static var frontmostApplication: NSRunningApplication? {
        guard allows("frontmostApplication") else { return nil }
        return NSWorkspace.shared.frontmostApplication
    }

    /// Opens a new instance of this app. `completion` gets whether it opened.
    static func relaunch(completion: @escaping @Sendable (Bool) -> Void) {
        guard allows("openApplication(at:configuration:)") else { completion(false); return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { app, error in
            completion(app != nil && error == nil)
        }
    }
}
