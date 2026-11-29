import AppKit
import XCTest
@testable import PilcrowApp

/// Stands in for LaunchServices: no real defaults are read or changed.
private final class FakeApps: AppLookup {
    var handler: URL?
    var identifiers: [URL: String] = [:]
    var installed: [String: URL] = [:]
    private(set) var askedToOpen: [URL] = []

    func urlForApplication(toOpen url: URL) -> URL? {
        askedToOpen.append(url)
        return handler
    }

    func urlForApplication(withBundleIdentifier bundleIdentifier: String) -> URL? { installed[bundleIdentifier] }

    func bundleIdentifier(ofApplicationAt url: URL) -> String? { identifiers[url] }
}

final class SendTerminalTests: XCTestCase {
    private let script = URL(fileURLWithPath: "/Users/me/Library/Application Support/Pilcrow/Outbox/ID/send.command")
    private let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")

    private func apps(defaultApp: URL?, identifier: String?) -> FakeApps {
        let apps = FakeApps()
        apps.installed["com.apple.Terminal"] = terminal
        apps.handler = defaultApp
        if let defaultApp, let identifier { apps.identifiers[defaultApp] = identifier }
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

    func testWorkspaceReadsBundleIdentifierFromTheAppOnDisk() {
        XCTAssertEqual(NSWorkspace.shared.bundleIdentifier(ofApplicationAt: terminal), "com.apple.Terminal")
        XCTAssertNil(NSWorkspace.shared.bundleIdentifier(ofApplicationAt: URL(fileURLWithPath: "/nonexistent/None.app")))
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
