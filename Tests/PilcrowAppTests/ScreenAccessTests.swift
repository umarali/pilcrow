import AppKit
import XCTest
@testable import PilcrowApp

/// Drives Open Settings through a fake system. Nothing here reaches TCC, System Settings or the
/// capture probe, which only runs once preflight passes.
@MainActor
final class ScreenAccessTests: XCTestCase {
    private final class FakeSystem {
        var granted = false
        var grantOnRequest = false
        var events: [String] = []
        let suite = "pilcrow-screen-access-" + UUID().uuidString
        lazy var defaults = UserDefaults(suiteName: suite)!

        var system: ScreenAccessSystem {
            ScreenAccessSystem(preflight: { self.granted }, request: {
                self.events.append("request")
                if self.grantOnRequest { self.granted = true }
                return self.granted
            }, openPrivacySettings: { self.events.append("open System Settings") }, defaults: defaults)
        }
    }

    private var fake: FakeSystem!
    private var permissions: Permissions!

    override func setUp() async throws {
        fake = FakeSystem()
        permissions = Permissions(screen: fake.system, stateChanged: { _ in }, willReopen: {}, reopenDidFail: {})
        XCTAssertFalse(permissions.refreshPreflight())
        XCTAssertEqual(permissions.state, .off)
    }

    override func tearDown() async throws {
        fake.defaults.removePersistentDomain(forName: fake.suite)
    }

    /// Clicks Open Settings and waits for the request it queues on the main queue.
    private func click() async {
        permissions.requestScreenAccess()
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        XCTAssertTrue(permissions.canStart, "The button is usable again once macOS answers")
    }

    func testFirstClickOnlyAsksMacOS() async {
        await click()
        XCTAssertEqual(fake.events, ["request"], "macOS shows its own prompt the first time")
    }

    func testLaterClicksAskMacOSAgainBeforeOpeningSystemSettings() async {
        await click()
        await click()
        await click()
        XCTAssertEqual(fake.events, ["request", "request", "open System Settings", "request", "open System Settings"])
    }

    /// After `tccutil reset ScreenCapture org.pilcrow.app`, macOS has no decision but the saved flag remains.
    func testResetAccessWithAStaleFlagStillAsksMacOS() async {
        fake.defaults.set(true, forKey: "ScreenRecordingRequested")
        await click()
        XCTAssertEqual(fake.events.first, "request", "Asking again is what makes macOS list Pilcrow after a reset")
        XCTAssertEqual(fake.events, ["request", "open System Settings"])
    }

    func testAccessGrantedByTheRequestSkipsSystemSettings() async {
        fake.defaults.set(true, forKey: "ScreenRecordingRequested")
        fake.grantOnRequest = true
        await click()
        XCTAssertEqual(fake.events, ["request"])
        XCTAssertTrue(permissions.screenGranted)
    }
}
