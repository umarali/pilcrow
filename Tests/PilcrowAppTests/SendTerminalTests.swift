import AppKit
import XCTest
@testable import PilcrowApp

/// Stands in for LaunchServices: no real defaults are read or changed.
private final class FakeApps: AppLookup {
    var handler: URL?
    var bundles: [URL: AppBundle] = [:]
    var installed: [String: URL] = [:]
    private(set) var askedToOpen: [URL] = []

    func urlForApplication(toOpen url: URL) -> URL? {
        askedToOpen.append(url)
        return handler
    }

    func urlForApplication(withBundleIdentifier bundleIdentifier: String) -> URL? { installed[bundleIdentifier] }

    func bundle(ofApplicationAt url: URL) -> AppBundle? { bundles[url] }
}

/// Records which thread read the handler's Info.plist.
private final class ThreadRecordingApps: AppLookup, @unchecked Sendable {
    let handler: URL
    let terminal: URL
    private let lock = NSLock()
    private var readOnMain: [Bool] = []
    var reads: [Bool] { lock.withLock { readOnMain } }

    init(handler: URL, terminal: URL) {
        self.handler = handler
        self.terminal = terminal
    }

    func urlForApplication(toOpen url: URL) -> URL? { handler }
    func urlForApplication(withBundleIdentifier bundleIdentifier: String) -> URL? { terminal }
    func bundle(ofApplicationAt url: URL) -> AppBundle? {
        lock.withLock { readOnMain.append(Thread.isMainThread) }
        return AppBundle(identifier: "com.mitchellh.ghostty", version: "1.3.0")
    }
}

final class SendTerminalTests: XCTestCase {
    private let script = URL(fileURLWithPath: "/Users/me/Library/Application Support/Pilcrow/Outbox/ID/send.command")
    private let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")

    private func apps(defaultApp: URL?, identifier: String?, version: String? = "1.3.0") -> FakeApps {
        let apps = FakeApps()
        apps.installed["com.apple.Terminal"] = terminal
        apps.handler = defaultApp
        if let defaultApp, let identifier { apps.bundles[defaultApp] = AppBundle(identifier: identifier, version: version) }
        return apps
    }

    func testDefaultHandlerThatRunsCommandFilesIsUsed() {
        let terminals = [
            "com.googlecode.iterm2": "/Applications/iTerm.app",
            "com.mitchellh.ghostty": "/Applications/Ghostty.app",
            "dev.warp.Warp-Stable": "/Applications/Warp.app",
            "dev.warp.Warp-Preview": "/Applications/WarpPreview.app",
            "com.apple.Terminal": "/System/Applications/Utilities/Terminal.app"
        ]
        for (identifier, path) in terminals {
            let app = URL(fileURLWithPath: path)
            let lookup = apps(defaultApp: app, identifier: identifier)
            XCTAssertEqual(SendTerminal.application(for: script, in: lookup), app, identifier)
            XCTAssertEqual(lookup.askedToOpen, [script], "The handler comes from the script itself")
        }
    }

    func testEditorOrUncheckedAppAsDefaultFallsBackToTerminal() {
        for (identifier, path) in ["com.microsoft.VSCode": "/Applications/Visual Studio Code.app",
                                   "com.barebones.bbedit": "/Applications/BBEdit.app",
                                   "net.kovidgoyal.kitty": "/Applications/kitty.app"] {
            let lookup = apps(defaultApp: URL(fileURLWithPath: path), identifier: identifier)
            XCTAssertEqual(SendTerminal.application(for: script, in: lookup), terminal, identifier)
        }
    }

    /// Ghostty before 1.3.0 types the script path unquoted, and the outbox path has a space.
    /// Tip builds report a short commit hash, which says nothing about the version.
    func testGhosttyBefore1_3FallsBackToTerminal() {
        let ghostty = URL(fileURLWithPath: "/Applications/Ghostty.app")
        for version in ["1.3.0", "1.3.1", "1.10.0", "2.0", "1.3.0-main+abc123"] {
            let lookup = apps(defaultApp: ghostty, identifier: "com.mitchellh.ghostty", version: version)
            XCTAssertEqual(SendTerminal.application(for: script, in: lookup), ghostty, version)
        }
        for version in ["1.2.3", "1.2.0", "1.1.3", "1.0.0", "0.9", "", "tip", "9c2f1ab",
                        "1234567", "1a2b3c4", "abc1234", "1.2.3x", "1..3"] as [String?] + [nil] {
            let lookup = apps(defaultApp: ghostty, identifier: "com.mitchellh.ghostty", version: version)
            XCTAssertEqual(SendTerminal.application(for: script, in: lookup), terminal, version ?? "no version")
        }
    }

    func testVersionDoesNotMatterForOtherTerminals() {
        let iTerm = URL(fileURLWithPath: "/Applications/iTerm.app")
        let lookup = apps(defaultApp: iTerm, identifier: "com.googlecode.iterm2", version: nil)
        XCTAssertEqual(SendTerminal.application(for: script, in: lookup), iTerm)
    }

    func testNoDefaultHandlerOrUnreadableBundleFallsBackToTerminal() {
        XCTAssertEqual(SendTerminal.application(for: script, in: apps(defaultApp: nil, identifier: nil)), terminal)
        let unreadable = apps(defaultApp: URL(fileURLWithPath: "/Applications/Gone.app"), identifier: nil)
        XCTAssertEqual(SendTerminal.application(for: script, in: unreadable), terminal)
    }

    func testMissingTerminalWithoutRunnableDefaultFindsNothing() {
        let lookup = apps(defaultApp: URL(fileURLWithPath: "/Applications/BBEdit.app"), identifier: "com.barebones.bbedit")
        lookup.installed = [:]
        XCTAssertNil(SendTerminal.application(for: script, in: lookup))
        let iTerm = URL(fileURLWithPath: "/Applications/iTerm.app")
        let withoutTerminal = apps(defaultApp: iTerm, identifier: "com.googlecode.iterm2")
        withoutTerminal.installed = [:]
        XCTAssertEqual(SendTerminal.application(for: script, in: withoutTerminal), iTerm)
    }

    func testWorkspaceReadsBundleFromTheAppOnDisk() throws {
        let bundle = try XCTUnwrap(WorkspaceApps().bundle(ofApplicationAt: terminal))
        XCTAssertEqual(bundle.identifier, "com.apple.Terminal")
        XCTAssertEqual(bundle.version, Bundle(url: terminal)?.infoDictionary?["CFBundleShortVersionString"] as? String)
        XCTAssertNotNil(bundle.version)
        XCTAssertNil(WorkspaceApps().bundle(ofApplicationAt: URL(fileURLWithPath: "/nonexistent/None.app")))
    }

    /// Send asks from the main actor, but a handler on a slow volume must not stall it:
    /// the Info.plist read happens elsewhere, fresh on every send.
    @MainActor
    func testSendReadsTheHandlerBundleOffTheMainActor() async {
        let ghostty = URL(fileURLWithPath: "/Applications/Ghostty.app")
        let lookup = ThreadRecordingApps(handler: ghostty, terminal: terminal)
        var chosen = await SendTerminal.resolve(for: script, in: lookup)
        XCTAssertEqual(chosen, ghostty)
        chosen = await SendTerminal.resolve(for: script, in: lookup)
        XCTAssertEqual(chosen, ghostty)
        XCTAssertEqual(lookup.reads, [false, false], "Each send reads Info.plist again, off the main thread")
    }

    /// Any terminal runs the same script, so the project path keeps its quoting.
    func testScriptStillQuotesProjectPathWithSpacesAndQuotes() throws {
        let project = "/tmp/My \"quoted\" project's folder"
        let script = try XCTUnwrap(DeliveryText.script(destination: .claudeCode, projectPath: project,
            imagePaths: [], messagePath: "/tmp/message-for-agent.md", shellPath: "/bin/sh"))
        let prefix = "#!/bin/sh\nexec '/bin/sh' -ilc "
        XCTAssertTrue(script.hasPrefix(prefix))
        // Let /bin/sh undo each quoting level with printf; nothing in the script runs.
        let invocation = try shellWord(String(script.dropFirst(prefix.count).dropLast()))
        let cd = try XCTUnwrap(invocation.components(separatedBy: "\n").first)
        XCTAssertTrue(cd.hasPrefix("cd ") && cd.hasSuffix(" || exit $?"), cd)
        XCTAssertEqual(try shellWord(String(cd.dropFirst(3).dropLast(" || exit $?".count))), project)
    }

    private func shellWord(_ quoted: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "printf %s " + quoted]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return String(decoding: data, as: UTF8.self)
    }
}
