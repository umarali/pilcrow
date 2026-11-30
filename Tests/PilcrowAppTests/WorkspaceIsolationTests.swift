import AppKit
import Synchronization
import XCTest
import PilcrowCore
@testable import PilcrowApp

/// No test reaches NSWorkspace. Under XCTest every Workspace call is refused, and by default a
/// refusal stops the run. This test records the refusals instead, to show each default seam is
/// covered: the terminal lookup and handoff, Finder, System Settings, the frontmost app and the
/// relaunch.
final class WorkspaceIsolationTests: XCTestCase {
    private final class Calls: Sendable {
        private let list = Mutex<[String]>([])
        func append(_ call: String) { list.withLock { $0.append(call) } }
        var all: [String] { list.withLock { $0 } }
    }

    /// A terminal that doesn't exist, so the lookup stand-in can't name a real app either.
    private struct MissingGhostty: AppLookup, Sendable {
        let url: URL
        func urlForApplication(toOpen url: URL) -> URL? { self.url }
        func urlForApplication(withBundleIdentifier bundleIdentifier: String) -> URL? { nil }
        func bundle(ofApplicationAt url: URL) -> AppBundle? { AppBundle(identifier: "com.mitchellh.ghostty", version: "1.3.0") }
    }

    @MainActor
    func testDefaultSeamsAreRefusedInTests() async throws {
        XCTAssertTrue(Workspace.isTesting)
        let calls = Calls()
        let previous = Workspace.refusal
        Workspace.refusal = { calls.append($0) }
        defer { Workspace.refusal = previous }

        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("pilcrow-workspace-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let project = scratch.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        let store = OutboxStore(root: scratch.appendingPathComponent("Pilcrow/Outbox"))
        let exports = ExportStore(temporary: scratch)
        func published(apps: (any AppLookup & Sendable)?) async throws -> FinishedCapture {
            let id = UUID()
            let item = try await store.prepare(id)
            let approval = ApprovalExport(id: id, folder: item, text: "Synthetic text", attachments: [], imageData: [],
                                          marks: [], spokenSummary: "", hudAnchor: .zero, finishStartedAt: 0, finishedAt: Date())
            _ = try await store.create(approval, imageData: [], destination: .clipboard, project: nil, shellPath: "/bin/zsh")
            if let apps {
                return FinishedCapture(approval: approval, outbox: store, exports: exports, shellPath: "/bin/zsh",
                                       published: true, apps: apps)
            }
            return FinishedCapture(approval: approval, outbox: store, exports: exports, shellPath: "/bin/zsh", published: true)
        }

        // Send with both defaults: the terminal lookup is refused, so nothing is handed off.
        let lookup = try await published(apps: nil)
        do {
            _ = try await lookup.send(to: .claudeCode, project: project)
            XCTFail("Send can't find a terminal without LaunchServices")
        } catch {}
        XCTAssertEqual(calls.all.first, "urlForApplication(toOpen:)")
        XCTAssertFalse(calls.all.contains("open(_:withApplicationAt:)"))

        // With a lookup stand-in, the default handoff is refused.
        let handoff = try await published(apps: MissingGhostty(url: scratch.appendingPathComponent("Missing/Ghostty.app")))
        do {
            _ = try await handoff.send(to: .claudeCode, project: project)
            XCTFail("The default handoff must not open the script")
        } catch {
            XCTAssertTrue(error is Workspace.Refused)
        }
        XCTAssertEqual(calls.all.last, "open(_:withApplicationAt:)")

        Workspace.reveal(scratch)
        ScreenAccessSystem.live.openPrivacySettings()
        XCTAssertNil(Workspace.frontmostApplication)
        let relaunched = Calls()
        Workspace.relaunch { opened in relaunched.append(opened ? "opened" : "not opened") }
        XCTAssertEqual(relaunched.all, ["not opened"])
        XCTAssertEqual(Array(calls.all.suffix(4)), ["activateFileViewerSelecting(_:)", "open(_:)", "frontmostApplication",
                                                   "openApplication(at:configuration:)"])
    }
}
