import AppKit
import PilcrowCore
import ScreenCaptureKit
import os

enum CaptureFailure: String, Sendable {
    case permissionNeeded = "permission needed"
    case unavailable
    case cancelled
    case timedOut = "timed out"
    case invalidCapture = "capture validation failed"
}

enum CaptureOutcome: Sendable {
    case image(CGImage, uptime: TimeInterval)
    case failed(CaptureFailure)
}

/// What a still leaves out so that no Pilcrow window reaches the PNG.
struct CaptureExclusion: Equatable {
    static let bundleID = "org.pilcrow.app"

    struct ListedWindow {
        let id: CGWindowID
        let ownerProcessID: pid_t?
        var ownerBundleID: String?
    }

    struct OwnWindow {
        /// Nil while AppKit has not given the window a window-server number.
        let id: CGWindowID?
        let isVisible: Bool
        let isCaption: Bool
    }

    /// Exclude each listed Pilcrow process, including any windows it opens after enumeration.
    var applications: Set<pid_t> = []
    /// Windows to exclude when this process is missing from the application inventory.
    var windows: Set<CGWindowID> = []
    /// Another running Pilcrow is missing from the filter and we cannot hide its windows.
    var missesPeer = false
    /// The caption is not among `windows` and can appear before the still, so it stays hidden.
    var holdsCaption = false
    /// A visible Pilcrow window is not among `windows`, so the still would show it.
    var missesVisibleWindow = false

    /// Without the app in the inventory, the filter can leave out only listed windows. The caption
    /// appears by itself during a session, so it is held hidden when it is not listed. Settings,
    /// Review and the receipt can't open during a session, so only a visible one blocks the still.
    static func plan(processID: pid_t, peerProcessIDs: Set<pid_t> = [], listedApplications: [pid_t],
                     listedWindows: [ListedWindow], own: [OwnWindow]) -> CaptureExclusion {
        let listed = Set(listedApplications)
        // A window can identify its owner even when the application list omits it.
        let windowCopies = listedWindows.filter { $0.ownerBundleID == bundleID }.compactMap(\.ownerProcessID)
        let peers = peerProcessIDs.union(windowCopies).subtracting([processID])
        let applications = peers.union([processID]).intersection(listed)
        let missesPeer = !peers.isSubset(of: listed)
        if applications.contains(processID) {
            return CaptureExclusion(applications: applications, missesPeer: missesPeer)
        }
        let ownIDs = Set(own.compactMap(\.id))
        let ownWindows = listedWindows.filter { $0.ownerProcessID == processID || ownIDs.contains($0.id) }
        let listedIDs = Set(ownWindows.map(\.id))
        let missing = own.filter { window in window.id.map { !listedIDs.contains($0) } ?? true }
        // An exception already owned by an excluded app would re-include that window.
        let excluded = Set(ownWindows.filter { window in
            guard let owner = window.ownerProcessID else { return true }
            return !applications.contains(owner)
        }.map(\.id))
        return CaptureExclusion(applications: applications, windows: excluded, missesPeer: missesPeer,
                                holdsCaption: missing.contains(where: \.isCaption),
                                missesVisibleWindow: missing.contains { $0.isVisible && !$0.isCaption })
    }
}

/// The live-words caption, which a still keeps hidden when it can't leave it out.
@MainActor
protocol CaptionHolding: AnyObject {
    /// Hides the caption at once and keeps it hidden until the returned release runs.
    func holdHidden() -> () -> Void
}

@MainActor
final class CaptureTask {
    private static let timeout: Duration = .seconds(5)
    private weak var caption: (any CaptionHolding)?
    private var releaseCaption: (() -> Void)?
    private var completion: ((CaptureOutcome) -> Void)?
    private var capture: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var waiter: CheckedContinuation<Void, Never>?

    convenience init(frame: Frame, scale: CGFloat, caption: (any CaptionHolding)?,
                     source: StillSource = .screenCaptureKit,
                     completion: @escaping (CaptureOutcome) -> Void) {
        self.init(caption: caption, completion: completion) { holdCaption in
            await Capture.frame(frame, scale: scale, holdCaption: holdCaption, source: source)
        }
    }

    /// `capture` calls `holdCaption` before a still that needs the caption hidden. It returns
    /// false once the task has resolved. The hold lasts until the task resolves, even if the
    /// capture never returns; a later image is discarded.
    init(caption: (any CaptionHolding)?, timeout: Duration = CaptureTask.timeout,
         completion: @escaping (CaptureOutcome) -> Void,
         capture operation: @escaping @MainActor (_ holdCaption: @escaping @MainActor () -> Bool) async -> CaptureOutcome) {
        self.caption = caption
        self.completion = completion
        let expires = ContinuousClock.now + timeout
        capture = Task { [weak self] in
            let outcome = await operation { self?.holdCaption() ?? false }
            guard !Task.isCancelled else { return }
            self?.resolve(ContinuousClock.now < expires ? outcome : .failed(.timedOut))
        }
        // ScreenCaptureKit may stay suspended after cancellation. Finish waits for
        // the resolved outcome, which the deadline supplies even if capture is stuck.
        deadline = Task { [weak self] in
            do { try await Task.sleep(until: expires, clock: .continuous) }
            catch { return }
            self?.resolve(.failed(.timedOut))
        }
    }

    func cancel() {
        resolve(.failed(.cancelled))
    }

    func wait() async {
        guard completion != nil else { return }
        await withCheckedContinuation {
            precondition(waiter == nil, "A capture supports one waiter")
            waiter = $0
        }
    }

    private func holdCaption() -> Bool {
        guard completion != nil else { return false }
        if releaseCaption == nil { releaseCaption = caption?.holdHidden() }
        return true
    }

    private func resolve(_ outcome: CaptureOutcome) {
        guard let completion else { return }
        self.completion = nil
        releaseCaption?()
        releaseCaption = nil
        capture?.cancel()
        capture = nil
        deadline?.cancel()
        deadline = nil
        completion(outcome)
        waiter?.resume()
        waiter = nil
    }
}

@MainActor
enum Capture {
    private static let log = Logger(subsystem: "org.pilcrow.app", category: "capture")

    static func probe() async -> Bool {
        guard !Task.isCancelled, CGPreflightScreenCaptureAccess() else { return false }
        let displayID = CGMainDisplayID()
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard !Task.isCancelled, CGPreflightScreenCaptureAccess() else { return false }
            guard let display = content.displays.first(where: { $0.displayID == displayID }),
                  let screen = NSScreen.screens.first(where: { $0.displayID == displayID }) else {
                log.notice("Main display missing for Screen Recording probe")
                return false
            }
            let configuration = SCStreamConfiguration()
            let region = CGRect(x: 0, y: 0, width: 16, height: 16)
            configuration.sourceRect = region
            configuration.width = Int((region.width * screen.backingScaleFactor).rounded())
            configuration.height = Int((region.height * screen.backingScaleFactor).rounded())
            configuration.showsCursor = false
            // The probe's pixels are discarded, so it leaves out what it can.
            let filter = filter(exclusion(in: content), for: display, in: content)
            _ = try await SCScreenshotManager.captureImage(contentFilter: filter,
                                                           configuration: configuration)
            return !Task.isCancelled
        } catch {
            _ = failure(at: "Screen Recording probe", error: error)
            return false
        }
    }

    /// Takes a still of `frame`'s display, leaving out Pilcrow's windows. Hides the caption
    /// through `holdCaption` first when `source` can't leave it out.
    static func frame(_ frame: Frame, scale: CGFloat, holdCaption: @MainActor () -> Bool,
                      source: StillSource = .screenCaptureKit) async -> CaptureOutcome {
        let size = CGSize(width: frame.boundsInPoints.width, height: frame.boundsInPoints.height)
        guard !Task.isCancelled else { return .failed(.cancelled) }
        guard source.hasAccess() else {
            log.notice("Frame Screen Recording preflight denied")
            return .failed(.permissionNeeded)
        }
        let listed: StillSource.Listing?
        do {
            listed = try await source.list(frame.displayID)
        } catch {
            return failure(at: "SCShareableContent", error: error, hasAccess: source.hasAccess)
        }
        guard !Task.isCancelled else { return .failed(.cancelled) }
        guard let listing = listed else {
            log.notice("Marked display missing from shareable content")
            return .failed(.unavailable)
        }
        guard let screen = source.screen(frame.displayID), screen.size == size, screen.scale == scale else {
            log.notice("Display geometry changed before capture")
            return .failed(.unavailable)
        }

        guard !listing.exclusion.missesPeer else {
            log.notice("A running Pilcrow is missing from shareable applications; no still")
            return .failed(.unavailable)
        }
        if listing.exclusion.missesVisibleWindow {
            log.notice("A visible Pilcrow window is missing from shareable content; no still")
            return .failed(.unavailable)
        }
        if listing.exclusion.holdsCaption {
            log.notice("Caption missing from shareable content; hiding it for the still")
            guard holdCaption() else { return .failed(.cancelled) }
        }
        guard !Task.isCancelled else { return .failed(.cancelled) }
        guard source.hasAccess() else { return .failed(.permissionNeeded) }
        let image: CGImage
        do {
            image = try await listing.shoot(size, scale)
        } catch {
            return failure(at: "captureImage", error: error, hasAccess: source.hasAccess)
        }
        guard !Task.isCancelled else { return .failed(.cancelled) }
        // A second copy may have launched while ScreenCaptureKit was taking the still.
        guard source.peerProcessIDs().isSubset(of: listing.exclusion.applications) else {
            log.notice("Another Pilcrow appeared during capture; discarding the still")
            return .failed(.unavailable)
        }
        return .image(image, uptime: ProcessInfo.processInfo.systemUptime)
    }

    /// Lists ScreenCaptureKit's content and shoots with a filter built from it.
    fileprivate static func listScreenCaptureKit(_ displayID: CGDirectDisplayID) async throws -> StillSource.Listing? {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { return nil }
        let exclusion = exclusion(in: content)
        return .init(exclusion: exclusion) { size, scale in
            let filter = filter(exclusion, for: display, in: content)
            // Newly created filters may report incomplete metadata. Configure from the
            // display geometry and let Core validate the resulting image's aspect ratio.
            if filter.contentRect.size != size { log.notice("Filter content rectangle size differs") }
            if CGFloat(filter.pointPixelScale) != scale { log.notice("Filter pixel scale differs") }

            let configuration = SCStreamConfiguration()
            configuration.width = Int((size.width * scale).rounded())
            configuration.height = Int((size.height * scale).rounded())
            configuration.showsCursor = false
            configuration.captureResolution = .best
            if let name = CGDisplayCopyColorSpace(displayID).name {
                configuration.colorSpaceName = name
            }
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        }
    }

    private static func exclusion(in content: SCShareableContent) -> CaptureExclusion {
        let pid = ProcessInfo.processInfo.processIdentifier
        let listedCopies = content.applications.filter { $0.bundleIdentifier == CaptureExclusion.bundleID }.map(\.processID)
        return CaptureExclusion.plan(
            processID: pid, peerProcessIDs: peerProcessIDs().union(listedCopies).subtracting([pid]),
            listedApplications: content.applications.map(\.processID),
            listedWindows: content.windows.map {
                .init(id: $0.windowID, ownerProcessID: $0.owningApplication?.processID,
                      ownerBundleID: $0.owningApplication?.bundleIdentifier)
            },
            own: NSApp.windows.map {
                .init(id: $0.windowNumber > 0 ? CGWindowID(exactly: $0.windowNumber) : nil,
                      isVisible: $0.isVisible, isCaption: $0 is LiveWordsPanel)
            })
    }

    private static func filter(_ exclusion: CaptureExclusion, for display: SCDisplay,
                               in content: SCShareableContent) -> SCContentFilter {
        let apps = content.applications.filter { exclusion.applications.contains($0.processID) }
        let windows = content.windows.filter { exclusion.windows.contains($0.windowID) }
        if apps.isEmpty { return SCContentFilter(display: display, excludingWindows: windows) }
        return SCContentFilter(display: display, excludingApplications: apps, exceptingWindows: windows)
    }

    fileprivate static func peerProcessIDs() -> Set<pid_t> {
        let copies = NSRunningApplication.runningApplications(withBundleIdentifier: CaptureExclusion.bundleID)
        return Set(copies.map(\.processIdentifier)).subtracting([ProcessInfo.processInfo.processIdentifier])
    }

    private static func failure(at step: String, error: Error,
                                hasAccess: @MainActor () -> Bool = CGPreflightScreenCaptureAccess) -> CaptureOutcome {
        guard !Task.isCancelled else { return .failed(.cancelled) }
        if let streamError = error as? SCStreamError {
            log.notice("\(step, privacy: .public) failed with SCStreamError \(streamError.code.rawValue, privacy: .public)")
            if streamError.code == .userDeclined { return .failed(.permissionNeeded) }
        } else {
            let error = error as NSError
            log.notice("\(step, privacy: .public) failed with \(error.domain, privacy: .public) code \(error.code, privacy: .public)")
        }
        return .failed(hasAccess() ? .unavailable : .permissionNeeded)
    }
}

/// What a still needs from the system. Tests stand in for ScreenCaptureKit and the screens.
@MainActor
struct StillSource {
    struct Listing {
        /// What the still can leave out, from the same inventory.
        var exclusion: CaptureExclusion
        /// Takes the still at the display's size in points and backing scale.
        var shoot: @MainActor (_ size: CGSize, _ scale: CGFloat) async throws -> CGImage
    }

    /// Screen Recording access, checked without prompting.
    var hasAccess: @MainActor () -> Bool
    /// Lists shareable content, or nil when it doesn't list the display.
    var list: @MainActor (_ displayID: CGDirectDisplayID) async throws -> Listing?
    /// The display's current size in points and backing scale, if it is still attached.
    var screen: @MainActor (_ displayID: CGDirectDisplayID) -> (size: CGSize, scale: CGFloat)?

    /// Read again after the shot to catch a copy launched since the shareable-content inventory.
    var peerProcessIDs: @MainActor () -> Set<pid_t> = { [] }

    static let screenCaptureKit = StillSource(
        hasAccess: { CGPreflightScreenCaptureAccess() },
        list: { try await Capture.listScreenCaptureKit($0) },
        screen: { id in
            NSScreen.screens.first(where: { $0.displayID == id }).map { ($0.frame.size, $0.backingScaleFactor) }
        },
        peerProcessIDs: { Capture.peerProcessIDs() })
}
