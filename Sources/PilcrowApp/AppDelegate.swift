import AppKit
import Carbon

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private let start = NSMenuItem(title: "Start annotating", action: #selector(toggleFromMenu), keyEquivalent: "")
    private let reviewLast = NSMenuItem(title: "Review last capture…", action: #selector(reviewLastCapture), keyEquivalent: "")
    private let settingsItem = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
    private let result = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var resultID: UUID?
    private let screenRecording = NSMenuItem(title: "Screen Recording needed…", action: #selector(showSettings), keyEquivalent: "")
    private let shortcutWarning = NSMenuItem(title: "Shortcut unavailable", action: nil, keyEquivalent: "")
    private lazy var permissions: Permissions = Permissions(stateChanged: { [weak self] _ in
        self?.screenRecording.isHidden = self?.permissions.screenGranted == true
    }, willReopen: { [weak self] in
        self?.releaseAnnotateHotKey()
    }, reopenDidFail: { [weak self] in
        self?.registerAnnotateHotKey()
    })
    private let hotKeys = HotKeys()
    private lazy var recorder = ShortcutRecorder(release: { [weak self] in
        self?.releaseAnnotateHotKey()
    }, register: { [weak self] shortcut, chord in
        guard let self else { return false }
        if shortcut == .annotate {
            return self.hotKeys.register(.annotate, chord: chord) { [weak self] in self?.toggle(.hotkey) }
        }
        let registered = self.hotKeys.register(.undo, chord: chord, pressed: {})
        self.hotKeys.unregister(.undo)
        return registered
    }, restore: { [weak self] in self?.registerAnnotateHotKey() })
    private var settings: SettingsWindow?
    private var colour = PilcrowColour.load(from: .standard)
    private var annotateRetry: Task<Void, Never>?
    private var session: AnnotationSession?
    private let exports: ExportStore
    private let outbox: OutboxStore
    /// Builds Review for a held capture. Tests record a stand-in instead of a window.
    private let makeReview: (FinishedCapture, ReviewEvents) -> any ReviewPresenting
    private var preview: (any ReviewPresenting)?
    private var hud: FinishHUD?
    /// The capture the HUD and **Review last capture…** open. Internal for tests.
    var finishedCapture: FinishedCapture?
    private var retention: Task<Void, Never>?
    private(set) var clearingSent = false
    private var quitting = false
    /// Review waits for the store to protect its capture before it shows.
    private var openingReview = false
    private var removingCapture = false
    private var deliveryBusy: Bool { removingCapture || openingReview || finishedCapture?.isSending == true || preview?.isSending == true }
    private var displayLayout: [CGDirectDisplayID: DisplayLayout] = [:]
    /// Start is waiting for its permission check. Internal for tests.
    var checkingStart = false
    private var finishing = false

    private struct DisplayLayout: Equatable {
        let frame: NSRect
        let scale: CGFloat
    }

    /// Tests pass disposable stores and keep Review's window hidden.
    init(outbox: OutboxStore = OutboxStore(), exports: ExportStore = ExportStore(),
         makeReview: @escaping (FinishedCapture, ReviewEvents) -> any ReviewPresenting = { capture, events in
             ApprovalPreview(capture: capture, statusChanged: events.statusChanged,
                             discarded: events.discarded, finished: events.finished)
         }) {
        self.outbox = outbox
        self.exports = exports
        self.makeReview = makeReview
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            await exports.removeStale()
            if !(await outbox.pruneBeforeSend()) { showResult("Couldn’t remove expired captures") }
        }
        retention = Retention.repeating { [weak self] in await self?.removeExpiredCaptures() }
        displayLayout = snapshotDisplays()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = makeStatusMenu()
        menu.delegate = self
        item.menu = menu
        NSApp.mainMenu = makeApplicationMenu()
        item.button?.setAccessibilityLabel("Pilcrow")
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(keyboardLayoutChanged),
            name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil)
        registerAnnotateHotKey()
        permissions.refreshPreflight()
        Task {
            let shell = await Task.detached { LoginShell.path }.value
            async let claude = CommandAvailability.shared.available("claude", shellPath: shell)
            async let codex = CommandAvailability.shared.available("codex", shellPath: shell)
            _ = await (claude, codex)
        }
    }

    /// Also used by tests without launching the app or registering hotkeys.
    func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for warning in [shortcutWarning, result] {
            warning.isEnabled = false
            warning.isHidden = true
        }
        screenRecording.isHidden = true
        for entry in [shortcutWarning, result, screenRecording, start, reviewLast] {
            entry.target = self
            menu.addItem(entry)
        }
        reviewLast.isEnabled = false
        menu.addItem(.separator())
        settingsItem.target = self
        menu.addItem(settingsItem)
        let quit = menu.addItem(withTitle: "Quit Pilcrow", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        updateShortcutDisplay()
        return menu
    }

    /// Key equivalents must also work while a normal Pilcrow window is key.
    func makeApplicationMenu() -> NSMenu {
        let main = NSMenu()
        let application = NSMenu()
        let settingsCommand = application.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settingsCommand.target = self
        application.addItem(.separator())
        let quit = application.addItem(withTitle: "Quit Pilcrow", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        let item = NSMenuItem(title: "Pilcrow", action: nil, keyEquivalent: "")
        item.submenu = application
        main.addItem(item)
        return main
    }

    private func registerAnnotateHotKey() {
        guard !recorder.isRecording else { return }
        annotateRetry?.cancel()
        annotateRetry = nil
        let label = hotKeys.label(for: .annotate)
        updateShortcutDisplay()
        shortcutWarning.title = "Shortcut unavailable " + label
        shortcutWarning.isHidden = true
        updateStatusIcon()
        item.button?.toolTip = "Pilcrow · " + label
        guard !tryRegisterAnnotateHotKey() else { return }
        stateLog.notice("Hotkey registration failed, retrying for up to 3 seconds")
        annotateRetry = Task { [weak self] in
            for _ in 0..<3 {
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
                guard let self, !Task.isCancelled else { return }
                if self.tryRegisterAnnotateHotKey() {
                    self.annotateRetry = nil
                    stateLog.notice("Hotkey registered after retry")
                    return
                }
            }
            guard let self else { return }
            self.annotateRetry = nil
            self.shortcutWarning.isHidden = false
            self.updateStatusIcon()
            self.item.button?.toolTip = "Pilcrow · Shortcut unavailable"
            stateLog.notice("Hotkey unavailable")
        }
    }

    private func updateStatusIcon() {
        let warning = !shortcutWarning.isHidden
        item.button?.image = StatusIcon.image(session != nil && !finishing ? .annotating : (warning ? .warning : .idle),
                                             colour: colour)
        item.button?.title = warning ? " ⚠" : ""
        item.button?.imagePosition = .imageLeft
    }

    private func tryRegisterAnnotateHotKey() -> Bool {
        hotKeys.isRegistered(.annotate) || hotKeys.register(.annotate) { [weak self] in self?.toggle(.hotkey) }
    }

    private func releaseAnnotateHotKey() {
        annotateRetry?.cancel()
        annotateRetry = nil
        hotKeys.unregister(.annotate)
    }

    private func updateShortcutDisplay() {
        let title = session == nil ? "Start annotating" : "Finish annotating"
        start.title = title
        // Presentation only. Carbon owns the action, so the menu has no key equivalent.
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .right, location: 260)]
        start.attributedTitle = NSAttributedString(string: title + "\t" + hotKeys.settings.start.glyph,
            attributes: [.paragraphStyle: paragraph])
    }

    @objc private func keyboardLayoutChanged() {
        releaseAnnotateHotKey()
        registerAnnotateHotKey()
        settings?.refreshLabels()
        session?.keyboardLayoutChanged()
        updateShortcutDisplay()
    }

    /// Opening Pilcrow again while it runs (Finder, Spotlight, `open`) shows Settings, as menu-bar apps usually do.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    @objc private func showSettings() {
        guard canShowSettings else { return }
        presentSettings()
    }

    private func presentSettings() {
        if settings == nil {
            settings = SettingsWindow(hotKeys: hotKeys, recorder: recorder, permissions: permissions,
                outbox: outbox, exports: exports, colour: colour, canClear: { [weak self] in self?.canClearCaptures == true },
                clear: { [weak self] in self?.clearSentCaptures() },
                colourChanged: { [weak self] colour in
                    guard let self else { return }
                    self.colour = colour
                    colour.save(to: .standard)
                    self.updateStatusIcon()
                },
                changed: { [weak self] in self?.updateShortcutDisplay() })
        }
        settings?.show()
    }

    @objc private func toggleFromMenu() { toggle(.menu) }

    private var canShowSettings: Bool {
        session == nil && !checkingStart && !finishing && !deliveryBusy && !clearingSent && !quitting
    }

    private var canClearCaptures: Bool { canShowSettings }

    private func toggle(_ trigger: AnnotationSession.Trigger) {
        guard !finishing, !deliveryBusy, !clearingSent, !quitting, !recorder.isRecording else { return }
        if let session { session.finish(trigger); return }
        if let preview {
            guard !preview.isSending else { preview.bringForward(); return }
            preview.cancel()
        }
        guard permissions.canStart else {
            presentSettings()
            return
        }
        guard !checkingStart else { return }
        checkingStart = true
        stateLog.notice("Start requested via \(trigger.rawValue, privacy: .public)")
        permissions.checkForStart { [weak self] state in
            guard let self else { return }
            self.checkingStart = false
            if state == .available {
                self.settings?.close()
                self.openSession()
            } else {
                self.presentSettings()
            }
        }
    }

    private func openSession() {
        settings?.close()
        hud?.dismiss()
        hud = nil
        // The receipt uses the colour this session draws with, even if Settings changes it later.
        let sessionColour = colour
        let current = AnnotationSession(exports: exports, outbox: outbox, hotKeys: hotKeys, colour: sessionColour, closing: { [weak self] in
            self?.finishing = true
            self?.updateStatusIcon()
            self?.start.isEnabled = false
        }, completed: { [weak self] approval, message in
            guard let self else { return }
            self.showResult(message)
            self.session = nil
            self.updateStatusIcon()
            self.updateShortcutDisplay()
            guard let approval else {
                self.finishing = false
                self.start.isEnabled = true
                return
            }
            Task {
                let shell = await Task.detached { LoginShell.path }.value
                var kept = approval
                var saveFailed = false
                do {
                    let folder = try await self.outbox.create(approval, imageData: approval.imageData,
                        destination: .clipboard, project: nil, shellPath: shell)
                    kept = approval.relocated(to: folder)
                    if approval.folder != folder { await self.exports.discard(approval.folder) }
                } catch {
                    saveFailed = true
                    // Never delete the only export. A recovery copy uses its own
                    // paths, so the clipboard stays useful even without a manifest.
                    if let recovered = try? await self.exports.recover(approval) { kept = recovered }
                    await self.exports.retain(kept.folder)
                }
                let capture = FinishedCapture(approval: kept, outbox: self.outbox,
                    exports: self.exports, shellPath: shell, published: !saveFailed)
                self.finishedCapture = capture
                let copied: Bool
                do { try capture.copy(); copied = true }
                catch { copied = false }
                let notice = self.showResult(saveFailed ? "Couldn’t save capture" : (copied ? "Copied · ⌘V" : "Couldn’t copy capture"))
                self.showHUD(capture, colour: sessionColour, copied: copied, saveFailed: saveFailed,
                             successNotice: copied && !saveFailed ? notice : nil)
                let milliseconds = (ProcessInfo.processInfo.systemUptime - approval.finishStartedAt) * 1000
                stateLog.notice("Finish-to-HUD: \(milliseconds, privacy: .public) ms, including voice drain")
                self.finishing = false
                self.start.isEnabled = true
                if !(await self.outbox.pruneBeforeSend()) {
                    stateLog.error("Outbox retention: failed after Finish")
                }
            }
        })
        if current.open() {
            session = current
            updateStatusIcon()
            updateShortcutDisplay()
            if let resultID { expireResult(resultID) }
        } else {
            showResult("No display available")
        }
    }

    /// The hourly pass. Review holds its capture through the stores, so it stays until Review closes.
    private func removeExpiredCaptures() async {
        let last = finishedCapture
        let lastWasStored = await last?.isStored() == true
        if !(await outbox.pruneBeforeSend()) {
            stateLog.error("Outbox retention: failed on the hourly pass")
        }
        await exports.removeStale()
        // Forget a last capture this pass removed, or a words-only one past 24 hours, so
        // neither the menu nor its receipt reopens it.
        guard let last else { return }
        let removed = lastWasStored ? !(await last.isStored()) : false
        let expired = Date().timeIntervalSince(last.approval.finishedAt) > DeliveryText.retention
        guard removed || expired, finishedCapture === last, preview?.capture !== last else { return }
        forget(last)
    }

    /// Let go of the last capture and its receipt, including the receipt's Review action.
    private func forget(_ capture: FinishedCapture) {
        if finishedCapture === capture { finishedCapture = nil }
        if let hud, hud.shows(capture) {
            hud.dismiss()
            self.hud = nil
        }
    }

    private func showHUD(_ capture: FinishedCapture, colour: PilcrowColour, copied: Bool, saveFailed: Bool, successNotice: UUID?) {
        hud?.dismiss()
        let hud = FinishHUD(capture: capture, copied: copied, saveFailed: saveFailed, colour: colour,
            review: { [weak self] in self?.review(capture) },
            didDismiss: { [weak self] in
                if let successNotice { self?.expireResult(successNotice) }
                // A faded receipt is done; drop it so it holds nothing.
                if self?.hud?.dismissed == true { self?.hud = nil }
            })
        self.hud = hud
        hud.show()
    }

    @objc private func reviewLastCapture() {
        guard canShowSettings, let capture = finishedCapture else { return }
        hud?.dismiss()
        review(capture)
    }

    /// Both Review entry points, the menu and the receipt, open only the last capture while
    /// no session, Start check, Clear, send or Quit is under way.
    private func canReview(_ capture: FinishedCapture) -> Bool {
        canShowSettings && finishedCapture === capture && !capture.isSending && !capture.isDiscarded
    }

    /// Review shows only a capture the stores now protect. One that retention or Clear
    /// already removed is unavailable and forgotten; a busy one stays for another try.
    /// The returned task lets tests wait for the stores.
    @discardableResult
    func review(_ capture: FinishedCapture) -> Task<Void, Never>? {
        guard canReview(capture) else { return nil }
        if let preview { preview.bringForward(); return nil }
        openingReview = true
        return Task {
            let held = await capture.hold()
            openingReview = false
            switch held {
            case .held: break
            case .gone:
                forget(capture)
                showResult("Capture no longer available")
                return
            case .busy:
                showResult("Capture busy. Try again.")
                return
            case .failed:
                showResult("Couldn’t open capture")
                return
            }
            // The hourly pass may have let go of this capture while the stores worked.
            guard canReview(capture), preview == nil else {
                await capture.release()
                return
            }
            let preview = makeReview(capture, ReviewEvents(
                statusChanged: { [weak self] in self?.showResult($0) },
                discarded: { [weak self] in self?.captureDiscarded(capture) },
                finished: { [weak self] in
                    self?.preview = nil
                    Task { await capture.release() }
                }))
            self.preview = preview
            preview.show()
        }
    }

    private func captureDiscarded(_ capture: FinishedCapture) {
        hud?.dismiss()
        hud = nil
        finishedCapture = nil
        removingCapture = true
        showResult("Removing capture…")
        Task {
            defer { removingCapture = false; settings?.refreshCaptures() }
            do {
                try await capture.finishDiscard()
                showResult("Discarded capture")
            } catch {
                showResult("Couldn’t remove capture. Retry in Settings → Clear.")
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        screenRecording.isHidden = permissions.refreshPreflight()
        reviewLast.isEnabled = finishedCapture != nil && canShowSettings
        settingsItem.isEnabled = canShowSettings
        screenRecording.isEnabled = canShowSettings
        start.isEnabled = !finishing && !deliveryBusy && !clearingSent && !quitting && !recorder.isRecording
        updateShortcutDisplay()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        let updated = snapshotDisplays()
        guard updated != displayLayout else { return }
        displayLayout = updated
        session?.finish(.displayChange)
    }

    private func snapshotDisplays() -> [CGDirectDisplayID: DisplayLayout] {
        var layout: [CGDirectDisplayID: DisplayLayout] = [:]
        for screen in NSScreen.screens {
            guard let id = screen.displayID else { continue }
            layout[id] = DisplayLayout(frame: screen.frame, scale: screen.backingScaleFactor)
        }
        return layout
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !quitting else { return .terminateLater }
        guard !finishing, !deliveryBusy, !clearingSent else {
            showResult("Send in progress. Quit after delivery finishes.")
            return .terminateCancel
        }
        settings?.close()
        quitting = true
        start.isEnabled = false
        session?.stopVoice()
        retention?.cancel()
        Task {
            hud?.dismiss()
            await exports.keepOnly(nil)
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        DistributedNotificationCenter.default().removeObserver(self)
        releaseAnnotateHotKey()
    }

    @discardableResult
    func showResult(_ message: String) -> UUID {
        let id = UUID()
        resultID = id
        result.title = message
        result.isHidden = false
        item?.button?.toolTip = message
        return id
    }

    func expireResult(_ id: UUID) {
        guard id == resultID else { return }
        resultID = nil
        result.isHidden = true
        if let button = item?.button, button.toolTip == result.title {
            button.toolTip = shortcutWarning.isHidden ? "Pilcrow · " + hotKeys.label(for: .annotate) : "Pilcrow · Shortcut unavailable"
        }
    }

    /// Settings → Clear. The returned task lets tests wait for the stores.
    @discardableResult
    func clearSentCaptures() -> Task<Void, Never>? {
        guard canClearCaptures else { return nil }
        clearingSent = true
        settings?.refreshCaptures()
        hud?.dismiss()
        hud = nil
        preview?.cancel()
        return Task {
            defer { clearingSent = false; settings?.refreshCaptures() }
            // Review is closed. Clear also lets go of its hold, even before the close's release runs.
            let left = (await exports.removeStale(clearAll: true)).adding(await outbox.prune(clearAll: true))
            if left.isEmpty {
                if let last = finishedCapture { forget(last) }
            } else if let last = finishedCapture, !(await last.isStored()), finishedCapture === last {
                // Even a partial Clear may have removed the last capture's files.
                forget(last)
            }
            // What another Pilcrow is using stays on disk, so say so; Settings keeps Clear available.
            showResult(left.report)
        }
    }

}
