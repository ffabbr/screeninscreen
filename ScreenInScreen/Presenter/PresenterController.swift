import Cocoa
import ScreenCaptureKit

/// The reverse of the preview mirror: shows the built-in Mac screen on an
/// external display, with chosen windows removed from the picture. Requires
/// the displays to be *extended* (not system-mirrored) — the output window
/// covers the external display while the user keeps working on the built-in
/// screen, and only what isn't hidden reaches the audience.
final class PresenterController: NSObject, SCStreamOutput, SCStreamDelegate {
    private(set) var isActive = false
    private(set) var outputDisplayID: CGDirectDisplayID?

    /// Windows the audience must not see. Session-scoped: window IDs don't
    /// survive an app relaunch, so persisting them would silently un-hide.
    private(set) var hiddenWindowIDs: Set<CGWindowID> = []

    /// How see-through hidden windows look on the presenter's own screen
    /// (0 = normal, opaque). Purely local — the audience never sees them.
    static let maxHiddenWindowTransparency: CGFloat = 0.9
    private static let transparencyDefaultsKey = "HiddenWindowTransparency"
    var hiddenWindowTransparency: CGFloat {
        didSet {
            UserDefaults.standard.set(Double(hiddenWindowTransparency), forKey: Self.transparencyDefaultsKey)
            veil.transparency = hiddenWindowTransparency
            pinner.alpha = 1 - hiddenWindowTransparency
            // Crossing zero starts/stops the veil's capture; any other change
            // is just an alpha tweak on the existing overlays.
            if (oldValue > 0) != (hiddenWindowTransparency > 0) { refreshVeil() }
        }
    }
    private let veil = HiddenWindowVeil()
    private var veilGeneration = 0

    /// Hidden windows pinned on top, click-through (session-only state).
    private(set) var isPinned = false
    private let pinner = WindowPinner()

    /// The audience's picture is held on its last frame (session-only).
    private(set) var isFrozen = false
    /// Thumbnail of the frozen picture on the presenter's own screen.
    private lazy var freezePreview = FreezePreview()
    private var freezeCaption = "Frozen"

    /// Our own windows (menus, panels, alerts) and macOS's screenshot UI
    /// (⌘⇧3/4/5) are kept off the audience's screen: they are excluded from
    /// the capture while the picture stays live. Only when a new one appears
    /// is the picture held — for the moment it takes the updated filter to
    /// reach the stream.
    private let privateWindows = PrivateWindowWatcher()
    /// Private windows a filter update has already been made for.
    private var handledPrivateWindows: Set<CGWindowID> = []
    private var privacyHold = false
    private var privacyHoldGeneration = 0
    /// The pointer is left out of the capture during a selection: it turns
    /// into the screenshot crosshair, which would give the game away.
    private var cursorHidden = false

    private var outputWindow: NSWindow?
    private let contentLayer = CALayer.forFrames()
    private lazy var relay = FrameRelay(layer: contentLayer)
    private var stream: SCStream?
    private let sampleQueue = DispatchQueue(label: "app.screeninscreen.presenter", qos: .userInitiated)
    /// Bumped by every start/stop — an older, still-suspended start sees the
    /// mismatch and backs out instead of clobbering newer state.
    private var streamGeneration = 0
    /// Bumped whenever the hidden set changes, so a stream that was starting
    /// up meanwhile knows its filter is already stale.
    private var filterVersion = 0
    /// Waiting for the newest filter to take effect, see `refreshCaptureFilters`.
    private var filterCompletions: [() -> Void] = []
    /// Automatic restarts since Presenter Mode was switched on (capped).
    private var restartAttempts = 0

    override init() {
        UserDefaults.standard.register(defaults: [Self.transparencyDefaultsKey: 0.3])
        let stored = CGFloat(UserDefaults.standard.double(forKey: Self.transparencyDefaultsKey))
        hiddenWindowTransparency = min(max(stored, 0), Self.maxHiddenWindowTransparency)
        super.init()
        veil.transparency = hiddenWindowTransparency
        pinner.alpha = 1 - hiddenWindowTransparency
        // A window parked or returned: the veil must stop/start covering it,
        // and the new overlay must be swept into the capture exclusions.
        pinner.onChange = { [weak self] in self?.refreshCaptureFilters() }
        privateWindows.onChange = { [weak self] in self?.privateWindowsChanged() }
        // Windows to veil are back on screen after a pause.
        veil.onResume = { [weak self] in self?.refreshVeil() }
        contentLayer.magnificationFilter = .trilinear
        contentLayer.minificationFilter = .trilinear
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    // MARK: lifecycle
    func start(on displayID: CGDirectDisplayID) {
        guard !isActive else { return }
        guard let source = DisplayHelper.builtin, displayID != source,
              let screen = DisplayHelper.screen(for: displayID) else {
            presentAlert("Presenter Mode needs an external display",
                         """
                         Connect the external monitor in *extended* mode (not \
                         mirrored), then enable Presenter Mode again.
                         """)
            return
        }
        isActive = true
        restartAttempts = 0
        outputDisplayID = displayID
        makeOutputWindow(on: screen)
        // Build the freeze thumbnail now, before the first capture filter, so
        // that filter's "exclude our own windows" sweep already covers it.
        _ = freezePreview
        privateWindows.start()
        scheduleStart()
    }

    func stop() {
        guard isActive else { return }
        setFrozen(false)
        privateWindows.stop()
        endPrivacyHold()
        handledPrivateWindows = []
        cursorHidden = false
        isActive = false
        outputDisplayID = nil
        outputWindow?.orderOut(nil)
        outputWindow = nil
        contentLayer.contents = nil
        Task { @MainActor [weak self] in
            guard let self, await self.tearDownStream() != nil else { return }
            // Frames kept arriving until the capture really stopped — none of
            // them may flash up on the next start.
            self.contentLayer.contents = nil
        }
    }

    /// User picked a different display in the menu while presenting.
    func moveOutput(to displayID: CGDirectDisplayID) {
        guard isActive, displayID != outputDisplayID,
              displayID != DisplayHelper.builtin,
              let screen = DisplayHelper.screen(for: displayID) else { return }
        outputDisplayID = displayID
        outputWindow?.setFrame(screen.frame, display: true)
        layoutContentLayer()
        reconfigure()
        if isFrozen { showFreezePreview() }   // output aspect may differ
    }

    // MARK: freeze

    /// Hold the audience's picture on its current frame — or let it go live
    /// again. While frozen, a thumbnail of what the audience sees sits in the
    /// bottom-left corner of the presenter's own screen. Only while active.
    func setFrozen(_ frozen: Bool, caption: String = "Frozen") {
        guard frozen != isFrozen, isActive else { return }
        isFrozen = frozen
        updateRelayPause()
        if frozen {
            freezeCaption = caption
            showFreezePreview()
            // On recent macOS, ScreenCaptureKit ignores `sharingType = .none`:
            // make sure the thumbnail is excluded from the frames captured
            // meanwhile, or the audience would see it the moment we resume.
            refreshCaptureFilters()
        } else {
            freezePreview.hide()
        }
    }

    /// The audience's picture holds while frozen *or* while a private window
    /// is being taken out of it — either one alone keeps it still.
    private func updateRelayPause() {
        relay.setPaused(isFrozen || privacyHold)
    }

    // MARK: private windows (ours, screenshot UI)

    private func privateWindowsChanged() {
        updateCursorVisibility()
        let fresh = privateWindows.windowIDs.subtracting(handledPrivateWindows)
        guard !fresh.isEmpty, isActive else { return }   // one going away needs no new filter
        if handledPrivateWindows.count > 4096 { handledPrivateWindows = privateWindows.windowIDs }
        handledPrivateWindows.formUnion(fresh)
        holdUntilExcluded()
    }

    /// New private windows are on screen but still part of the capture: hold
    /// the picture until the filter that removes them is in effect.
    private func holdUntilExcluded() {
        let generation = beginPrivacyHold()
        refreshCaptureFilters { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                guard let self, generation == self.privacyHoldGeneration else { return }
                // Frames from before the switch may have trickled in since —
                // they must never be what the audience sees on resume.
                self.relay.clear()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    self.endPrivacyHold(generation)
                }
            }
        }
        // Safety net, should the filter update never report back.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.endPrivacyHold(generation)
        }
    }

    /// Our menu-bar menu is about to open. Its window doesn't exist yet, so
    /// hold the picture *now*; once the window shows up, the watcher takes
    /// over (and if it is an old, already-excluded one, this simply expires).
    func holdForMenu() {
        guard isActive else { return }
        let generation = beginPrivacyHold()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.endPrivacyHold(generation)
        }
    }

    private func beginPrivacyHold() -> Int {
        privacyHoldGeneration += 1
        privacyHold = true
        updateRelayPause()
        return privacyHoldGeneration
    }

    /// Ends the hold — only the newest one when `generation` is given, so an
    /// older window's release can't cut short the wait for a newer one.
    private func endPrivacyHold(_ generation: Int? = nil) {
        if let generation, generation != privacyHoldGeneration { return }
        guard privacyHold else { return }
        privacyHold = false
        updateRelayPause()
    }

    private func updateCursorVisibility() {
        let hide = privateWindows.isSelecting
        guard hide != cursorHidden else { return }
        cursorHidden = hide
        applyConfiguration()
    }

    /// The thumbnail mimics the external display: its aspect ratio, with the
    /// frozen picture letterboxed exactly as the audience sees it.
    private func showFreezePreview() {
        guard let builtin = DisplayHelper.builtin,
              let screen = DisplayHelper.screen(for: builtin),
              let out = outputDisplayID else { return }
        freezePreview.show(image: contentLayer.contents, aspect: CGDisplayBounds(out).size,
                           caption: freezeCaption, on: screen)
    }

    // MARK: hidden windows
    func setHidden(_ ids: Set<CGWindowID>) {
        guard ids != hiddenWindowIDs else { return }
        hiddenWindowIDs = ids
        if isPinned { pinner.setTargets(ids) }   // newly ticked windows pin too
        refreshCaptureFilters()
    }

    /// Hidden windows currently parked behind a pinned copy.
    var parkedWindowIDs: Set<CGWindowID> { pinner.parkedIDs }

    /// Pin the hidden windows on top, click-through — or put them back.
    func setPinned(_ pinned: Bool) {
        isPinned = pinned
        pinner.setTargets(pinned ? hiddenWindowIDs : [])
    }

    /// Rebuild the veil's and the audience stream's filters from the current
    /// window set (our own windows, incl. fresh overlays, are excluded).
    /// `done` runs on the main thread once the new filter is in effect (or
    /// there was no stream to update).
    private func refreshCaptureFilters(then done: (() -> Void)? = nil) {
        filterVersion += 1
        let version = filterVersion
        if let done { filterCompletions.append(done) }
        refreshVeil()
        // No stream yet: one may be starting up — it re-checks `filterVersion`
        // once it is live and comes back here if its filter is stale.
        guard isActive, let s = stream else {
            runFilterCompletions()
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let filter = await self.makeFilter()
            // A newer refresh overtook this one: its window list is fresher,
            // so this filter must not replace it. It also runs our `done`.
            guard version == self.filterVersion else { return }
            if let filter {
                do { try await s.updateContentFilter(filter) }
                catch { await self.startStream() }   // stream died — rebuild it
            } else {
                NSLog("ScreenInScreen: could not update the hidden windows — window list unavailable")
            }
            if version == self.filterVersion { self.runFilterCompletions() }
        }
    }

    private func runFilterCompletions() {
        let completions = filterCompletions
        filterCompletions = []
        completions.forEach { $0() }
    }

    /// Bring the see-through overlays in line with the current state. The
    /// overlays are created synchronously, *before* any capture filter is
    /// built, so the filters' "exclude our own windows" sweep covers them.
    ///
    /// Deliberately independent of `isActive`: a ticked window looks
    /// see-through as soon as it's ticked, so the user can see what *will*
    /// be hidden before presenting (and without a monitor attached).
    ///
    /// Parked (pinned) windows are skipped — their pinned copy carries the
    /// transparency instead.
    private func refreshVeil() {
        let targets = hiddenWindowTransparency > 0 ? hiddenWindowIDs.subtracting(pinner.parkedIDs) : []
        veil.setTargets(targets)
        veilGeneration += 1
        guard !targets.isEmpty else { return }
        let generation = veilGeneration
        Task { @MainActor [weak self] in
            guard let self, let filter = await self.makeFilter() else { return }
            // A newer refresh overtook this one — its filter is stale.
            guard generation == self.veilGeneration else { return }
            self.veil.apply(filter)
        }
    }

    // MARK: output window
    private func makeOutputWindow(on screen: NSScreen) {
        let w = NSWindow(contentRect: screen.frame, styleMask: .borderless,
                         backing: .buffered, defer: false)
        w.backgroundColor = .black
        w.isOpaque = true
        w.isReleasedWhenClosed = false
        w.ignoresMouseEvents = true   // stray clicks fall through, never trapped
        // Every display gets its own translucent system menu bar, drawn above
        // .floating windows — only the shielding level (kiosk apps use it)
        // covers the whole screen including that menu bar.
        w.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        // Capturable on purpose: recording or screen-sharing the external
        // display (QuickTime, Zoom, …) must show exactly what the audience
        // sees — hidden windows already removed. No hall-of-mirrors: this
        // window lives on the output display, while our stream captures the
        // built-in one and excludes all of our own windows (see makeFilter).
        w.sharingType = .readOnly

        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        view.layer?.addSublayer(contentLayer)
        w.contentView = view
        outputWindow = w
        layoutContentLayer()
        w.orderFrontRegardless()
    }

    /// Aspect-fit the built-in screen's image on the output display, snapped
    /// to its pixel grid (same crispness rules as the preview mirror).
    private func layoutContentLayer() {
        guard let view = outputWindow?.contentView,
              let source = DisplayHelper.builtin else { return }
        let native = DisplayHelper.pixelSize(of: source)
        let bounds = view.bounds
        guard bounds.width > 1, bounds.height > 1 else { return }

        let scale = outputWindow?.screen?.backingScaleFactor ?? 1
        contentLayer.frame = ScreenGeometry.aspectFit(native, in: bounds, scale: scale)
        // Frames get Lanczos-resampled to exactly the layer's pixel size, so
        // the final composite is a 1:1 blit onto the output's pixel grid.
        relay.setTargetPixelSize(CGSize(width: contentLayer.frame.width * scale,
                                        height: contentLayer.frame.height * scale))
    }

    // MARK: stream

    /// Main actor: reads `hiddenWindowIDs`, which only the main thread mutates.
    @MainActor private func makeFilter() async -> SCContentFilter? {
        guard let source = DisplayHelper.builtin,
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
              let disp = content.displays.first(where: { $0.displayID == source })
        else { return nil }

        // Fetched with onScreenWindowsOnly:false so a hidden window that is
        // currently minimised stays excluded when it comes back.
        let pid = ProcessInfo.processInfo.processIdentifier
        let excluded = content.windows.filter { w in
            hiddenWindowIDs.contains(w.windowID) || w.owningApplication?.processID == pid
                || privateWindows.windowIDs.contains(w.windowID)
        }
        return SCContentFilter(display: disp, excludingWindows: excluded)
    }

    private func makeConfiguration() -> SCStreamConfiguration {
        let size = captureSize()
        let cfg = SCStreamConfiguration(width: size.width, height: size.height, queueDepth: 3,
                                        showsCursor: !cursorHidden)   // the audience should see the pointer
        cfg.colorSpaceName = CGColorSpace.sRGB
        return cfg
    }

    /// Capture at the built-in screen's full native resolution: asking the
    /// capture pipeline for a pre-shrunk frame hands the scaling to its
    /// mediocre scaler. The relay's Lanczos pass does the one downscale to
    /// the output's pixel grid instead, which keeps text crisp.
    private func captureSize() -> (width: Int, height: Int) {
        guard let source = DisplayHelper.builtin else { return (1920, 1080) }
        let native = DisplayHelper.pixelSize(of: source)
        return (Int(native.width) & ~1, Int(native.height) & ~1)
    }

    @MainActor private func startStream() async {
        guard let generation = await tearDownStream(), isActive else { return }

        let version = filterVersion
        let filter = await makeFilter()
        guard generation == streamGeneration, isActive else { return }
        guard let filter else {
            NSLog("ScreenInScreen: presenter stream error — window list unavailable")
            retryStream()
            return
        }
        let s = SCStream(filter: filter, configuration: makeConfiguration(), delegate: self)
        do {
            try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
            try await s.startCapture()
        } catch {
            NSLog("ScreenInScreen: presenter stream error — %@", error.localizedDescription)
            if generation == streamGeneration { retryStream() }
            return
        }
        guard generation == streamGeneration, isActive else {
            try? await s.stopCapture()   // stopped or superseded while starting up
            return
        }
        stream = s
        // A window was ticked while the stream was starting: its filter
        // predates that — bring it up to date before the audience notices.
        if version != filterVersion { refreshCaptureFilters() }
    }

    private func scheduleStart() {
        Task { @MainActor [weak self] in await self?.startStream() }
    }

    /// Stop the running stream and forget its frames. Returns the new stream
    /// generation, or nil if another start/stop took over meanwhile — then the
    /// relay may already hold the newer stream's first frame, and an idle
    /// screen won't send another one.
    @MainActor private func tearDownStream() async -> Int? {
        streamGeneration += 1
        let generation = streamGeneration
        if let old = stream {
            stream = nil
            try? await old.stopCapture()
        }
        guard generation == streamGeneration else { return nil }
        relay.clear()
        return generation
    }

    /// Apply the current capture size and pointer visibility.
    private func applyConfiguration() {
        stream?.updateConfiguration(makeConfiguration(), completionHandler: nil)
    }

    /// A display changed: adapt the capture — or, if it died earlier, take the
    /// opportunity to bring it back.
    private func reconfigure() {
        if stream != nil {
            applyConfiguration()
        } else {
            restartAttempts = 0
            scheduleStart()
        }
    }

    /// The capture died or didn't start: don't leave the audience on a frozen
    /// or black screen — try again in a second, a few times.
    private func retryStream() {
        guard isActive, restartAttempts < 3 else { return }
        restartAttempts += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.isActive, self.stream == nil else { return }
            self.scheduleStart()
        }
    }

    /// Output display unplugged or resolutions changed.
    @objc private func screensChanged() {
        // The built-in screen's resolution may have changed — rebuild the
        // veil's capture from scratch (rare event, simplest correct path).
        veil.setTargets([])
        refreshVeil()

        guard isActive else { return }
        guard let out = outputDisplayID,
              let screen = DisplayHelper.screen(for: out),
              DisplayHelper.builtin != nil else {
            stop()
            return
        }
        outputWindow?.setFrame(screen.frame, display: true)
        layoutContentLayer()
        reconfigure()
        if isFrozen { showFreezePreview() }   // re-anchor in the corner
    }

    // MARK: SCStreamOutput / delegate
    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        relay.handle(sb)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        NSLog("ScreenInScreen: presenter stream stopped — %@", error.localizedDescription)
        // "Stop sharing" in the system UI is the user's decision — respect it.
        let userStopped = (error as? SCStreamError)?.code == .userStopped
        DispatchQueue.main.async { [weak self] in
            guard let self, self.stream === stream else { return }
            self.stream = nil
            if !userStopped { self.retryStream() }
        }
    }

    private func presentAlert(_ message: String, _ info: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = info
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
