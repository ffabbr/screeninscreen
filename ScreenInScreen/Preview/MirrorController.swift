import Cocoa
import ScreenCaptureKit

/// Plain NSView that reports layout passes so the content layer can be kept
/// pixel-aligned while the window resizes.
final class PreviewView: NSView {
    var onLayout: (() -> Void)?
    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// Shows a live picture of the external monitor in a floating, resizable
/// window and forwards clicks inside it to that monitor.
final class MirrorController: NSObject, SCStreamOutput, SCStreamDelegate, NSWindowDelegate {
    private(set) var currentDisplayID: CGDirectDisplayID

    // UI
    private let window: NSWindow
    private let previewView = PreviewView()
    /// Frames are drawn into this layer, whose frame is the aspect-fit rect
    /// snapped to the device pixel grid. Capturing at exactly this layer's
    /// pixel size means frames are shown 1:1 with no resampling — the whole
    /// crispness story hinges on it.
    private let contentLayer = CALayer.forFrames()
    private static let frameAutosaveName = "ScreenInScreenPreview"

    // Capture
    private var stream: SCStream?
    private let sampleQueue = DispatchQueue(label: "app.screeninscreen.capture", qos: .userInitiated)
    /// Frames are captured at exactly the content layer's pixel size, so the
    /// stream's IOSurface goes straight into the layer — no copy, no readback.
    private lazy var relay = SurfaceRelay { [weak self] surface in
        guard let self, self.wantsStream else { return }
        self.contentLayer.contents = surface
    }
    /// Whether a capture should be running (the preview is shown). Set
    /// synchronously on the main thread; `syncStream` makes it so.
    private var wantsStream = false
    /// Bumped by every `syncStream`/shutdown — an older, still-suspended call
    /// sees the mismatch and backs out instead of clobbering newer state.
    private var streamGeneration = 0
    /// Automatic restarts since the last user-initiated start (capped).
    private var restartAttempts = 0

    // Remember frame in session
    private var lastFrame: NSRect?
    private var permissionAlertShown = false

    // Click-through
    private let forwarder = MouseForwarder()
    private static let clickThroughDefaultsKey = "ClickThroughEnabled"
    var clickThroughEnabled: Bool {
        didSet {
            UserDefaults.standard.set(clickThroughEnabled, forKey: Self.clickThroughDefaultsKey)
            refreshForwarding()
        }
    }

    init(displayID: CGDirectDisplayID) {
        currentDisplayID = displayID
        UserDefaults.standard.register(defaults: [Self.clickThroughDefaultsKey: true])
        clickThroughEnabled = UserDefaults.standard.bool(forKey: Self.clickThroughDefaultsKey)

        // window setup
        window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 900, height: 500),
                          styleMask: [.titled, .resizable, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = "ScreenInScreen — Preview"
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        // Invisible to all capture APIs — in presenter mode the audience must
        // never see our own UI mirrored onto the external display.
        window.sharingType = .none

        previewView.wantsLayer = true
        previewView.autoresizingMask = [.width, .height]
        previewView.layer?.backgroundColor = NSColor.black.cgColor

        contentLayer.magnificationFilter = .trilinear
        contentLayer.minificationFilter = .trilinear
        previewView.layer?.addSublayer(contentLayer)
        window.contentView = previewView

        // Always on top, and on every Space
        window.level = .floating
        window.collectionBehavior.insert([.canJoinAllSpaces, .fullScreenAuxiliary])

        super.init()
        window.delegate = self

        // restore last session's geometry, else centre
        if !window.setFrameUsingName(Self.frameAutosaveName) { window.center() }
        window.setFrameAutosaveName(Self.frameAutosaveName)

        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)

        forwarder.targetProvider = { [weak self] location in self?.forwardTarget(at: location) }
        previewView.onLayout = { [weak self] in self?.layoutContentLayer() }
        enforceAspectRatio()
        layoutContentLayer()
    }

    /// Lock window resizing to the mirrored display's aspect ratio and snap
    /// the current size to it (anchored at the top-left, so the window doesn't
    /// wander). Content ratio, not frame ratio — the title bar is extra.
    private func enforceAspectRatio() {
        let native = nativePixelSize()
        window.contentAspectRatio = NSSize(width: native.width, height: native.height)

        let content = window.contentRect(forFrameRect: window.frame)
        let height = (content.width * native.height / native.width).rounded()
        guard abs(height - content.height) > 0.5 else { return }
        var frame = window.frameRect(forContentRect:
            NSRect(x: content.minX, y: content.minY, width: content.width, height: height))
        frame.origin.y += window.frame.height - frame.height
        window.setFrame(frame, display: true)
    }

    // MARK: stream

    /// Bring the capture in line with what is wanted *right now*: stop any
    /// running stream, then — if the preview is shown — start one for the
    /// current display. Reads live state, so calls may overlap or arrive in
    /// any order; the newest one wins. Main actor: touches AppKit geometry.
    @MainActor private func syncStream() async {
        streamGeneration += 1
        let generation = streamGeneration

        if let old = stream {
            stream = nil
            try? await old.stopCapture()
        }
        // Superseded meanwhile: the relay may already hold the newer stream's
        // first frame, and an idle screen won't send another one.
        guard generation == streamGeneration else { return }
        relay.clear()
        guard wantsStream else { return }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            // Almost always missing Screen Recording permission — tell the user
            // instead of leaving them with a black window.
            if generation == streamGeneration { showPermissionAlert(error) }
            return
        }
        guard generation == streamGeneration, wantsStream,
              let disp = content.displays.first(where: { $0.displayID == currentDisplayID }) else { return }

        let filter = SCContentFilter(display: disp, excludingWindows: [])
        let cfg = makeConfiguration()
        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        do {
            try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
            try await s.startCapture()
        } catch {
            NSLog("ScreenInScreen: stream error — %@", error.localizedDescription)
            if generation == streamGeneration { retryStream() }
            return
        }
        guard generation == streamGeneration, wantsStream else {
            try? await s.stopCapture()   // hidden or superseded while starting up
            return
        }
        stream = s
        // The window may have been resized while the stream was starting.
        let size = captureSize()
        if size.width != cfg.width || size.height != cfg.height { reconfigureForCurrentSize() }
    }

    private func scheduleSync() {
        Task { @MainActor [weak self] in await self?.syncStream() }
    }

    // MARK: geometry — single source of truth for capture, layout & clicks

    private func nativePixelSize() -> CGSize {
        DisplayHelper.pixelSize(of: currentDisplayID)
    }

    private var backingScale: CGFloat { window.screen?.backingScaleFactor ?? 2 }

    /// Where the picture sits inside the preview view.
    private func contentRect() -> NSRect {
        ScreenGeometry.aspectFit(nativePixelSize(), in: previewView.bounds, scale: backingScale)
    }

    private func layoutContentLayer() {
        contentLayer.frame = contentRect()
    }

    private func makeConfiguration() -> SCStreamConfiguration {
        let size = captureSize()
        let cfg = SCStreamConfiguration(width: size.width, height: size.height, queueDepth: 5, showsCursor: true)
        cfg.colorSpaceName = CGColorSpace.sRGB
        return cfg
    }

    /// Capture at exactly the content layer's size in device pixels, so frames
    /// are displayed 1:1 — any mismatch means a blurry fractional rescale.
    /// Capped at the display's native pixel size (upscaling invents nothing),
    /// with a floor so a tiny window doesn't degrade the source for later.
    private func captureSize() -> (width: Int, height: Int) {
        let native = nativePixelSize()
        let rect = contentRect()
        let scale = backingScale

        var w = rect.width * scale
        var h = rect.height * scale
        if w < 640 {
            w = 640
            h = (w * native.height / native.width).rounded()
        }
        if w > native.width || h > native.height {
            w = native.width
            h = native.height
        }
        // even dimensions keep the video encoders happy
        return (Int(w.rounded()) & ~1, Int(h.rounded()) & ~1)
    }

    /// Re-negotiate capture resolution after the window size changed.
    /// Handed over synchronously, so of several quick resizes the last one wins.
    private func reconfigureForCurrentSize() {
        stream?.updateConfiguration(makeConfiguration(), completionHandler: nil)
    }

    func switchDisplay(to id: CGDirectDisplayID) {
        guard id != currentDisplayID else { return }
        currentDisplayID = id
        enforceAspectRatio()   // aspect ratio may differ
        layoutContentLayer()
        guard wantsStream else { return }
        restartAttempts = 0
        scheduleSync()
    }

    /// The mirrored monitor may have been unplugged — fall back to a live one.
    @objc private func screensChanged() {
        var needsRestart = false
        if !DisplayHelper.active.contains(currentDisplayID),
           let fallback = DisplayHelper.selectable.first {
            currentDisplayID = fallback
            needsRestart = true
        }
        enforceAspectRatio()             // resolution/aspect may have changed
        layoutContentLayer()
        // Also revive a capture that died earlier (display slept, …).
        guard wantsStream, needsRestart || stream == nil else { return }
        restartAttempts = 0
        scheduleSync()
    }

    // MARK: click-through mapping

    /// (Re)evaluate whether the event tap should be live. Cheap to call often.
    func refreshForwarding() {
        forwarder.wantsActive = clickThroughEnabled && window.isVisible && Accessibility.trusted
    }

    /// Mapping for a mouse event at `location` (CG global coordinates), or nil
    /// when the event should stay where it is.
    private func forwardTarget(at location: CGPoint) -> ForwardTarget? {
        guard clickThroughEnabled, window.isVisible,
              let target = currentForwardTarget(),
              target.imageRect.contains(location) else { return nil }

        // Only forward when the preview is actually the window that would be
        // hit — not when a menu, alert or another floating window covers it.
        guard NSWindow.windowNumber(at: ScreenGeometry.flip(location), belowWindowWithWindowNumber: 0) == window.windowNumber
        else { return nil }

        // Never redirect a click onto the preview itself (window overlaps the
        // region of the display it mirrors) — that way lies feedback weirdness.
        let remote = target.clamp(target.remotePoint(for: location))
        guard !window.frame.contains(ScreenGeometry.flip(remote)) else { return nil }

        return target
    }

    /// The preview's aspect-fit image area and the mirrored display, both in
    /// CG global coordinates. Nil while the geometry is degenerate.
    private func currentForwardTarget() -> ForwardTarget? {
        let display = CGDisplayBounds(currentDisplayID)
        let bounds = previewView.bounds
        guard display.width > 0, display.height > 0, bounds.width > 1, bounds.height > 1
        else { return nil }

        // Same rect the frames are rendered into — clicks and pixels agree.
        let rectOnScreen = window.convertToScreen(previewView.convert(contentRect(), to: nil))
        return ForwardTarget(imageRect: ScreenGeometry.flip(rectOnScreen), displayBounds: display)
    }

    // MARK: window helpers
    func showWindow() {
        let wasShown = wantsStream
        if let f = lastFrame { window.setFrame(f, display: true) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        refreshForwarding()
        wantsStream = true
        restartAttempts = 0
        if !wasShown || stream == nil { scheduleSync() }
    }

    var isWindowVisible: Bool { window.isVisible }

    func toggleWindow() {
        if window.isVisible { hideWindow() } else { showWindow() }
    }

    /// Hiding the preview tears the capture down — a background stream would
    /// keep the GPU and the display's capture path busy for nothing.
    private func hideWindow() {
        lastFrame = window.frame
        window.orderOut(nil)
        refreshForwarding()
        wantsStream = false
        scheduleSync()
    }

    func shutDown() {
        wantsStream = false
        streamGeneration += 1            // any start still in flight backs out
        guard let s = stream else { return }
        stream = nil
        s.stopCapture { _ in }
    }

    func windowWillClose(_ n: Notification) {
        lastFrame = window.frame
        // The window still counts as visible here — re-check once it's gone.
        DispatchQueue.main.async { [weak self] in self?.refreshForwarding() }
        wantsStream = false
        scheduleSync()
    }

    func windowDidEndLiveResize(_ n: Notification) { reconfigureForCurrentSize() }

    /// Zoom button / programmatic resizes never get a live-resize end.
    func windowDidResize(_ n: Notification) {
        guard !window.inLiveResize else { return }
        reconfigureForCurrentSize()
    }

    /// Dragged onto a display with a different scale factor — both the pixel
    /// alignment and the capture resolution are stale.
    func windowDidChangeBackingProperties(_ n: Notification) {
        layoutContentLayer()
        reconfigureForCurrentSize()
    }

    // MARK: SCStreamOutput
    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        relay.handle(sb)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        NSLog("ScreenInScreen: stream stopped — %@", error.localizedDescription)
        // "Stop sharing" in the system UI is the user's decision — respect it.
        let userStopped = (error as? SCStreamError)?.code == .userStopped
        DispatchQueue.main.async { [weak self] in
            guard let self, self.stream === stream else { return }
            self.stream = nil
            if userStopped { self.contentLayer.contents = nil } else { self.retryStream() }
        }
    }

    /// The capture died or didn't start: try again in a second, a few times.
    private func retryStream() {
        guard wantsStream, restartAttempts < 3 else {
            // Giving up: a black preview is honest, a frozen one is not.
            contentLayer.contents = nil
            return
        }
        restartAttempts += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.wantsStream, self.stream == nil else { return }
            self.scheduleSync()
        }
    }

    // MARK: permission
    private func showPermissionAlert(_ error: Error) {
        NSLog("ScreenInScreen: shareable content unavailable — %@", error.localizedDescription)
        // Deferred to the next main-loop turn: a modal alert must not run in
        // the middle of the stream start-up that reported the error.
        DispatchQueue.main.async { [weak self] in self?.runPermissionAlert() }
    }

    private func runPermissionAlert() {
        guard !permissionAlertShown else { return }
        permissionAlertShown = true

        let alert = NSAlert()
        alert.messageText = "ScreenInScreen needs Screen Recording access"
        alert.informativeText = """
            Enable ScreenInScreen under System Settings ▸ Privacy & Security ▸ \
            Screen & System Audio Recording, then toggle the preview again.
            """
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        permissionAlertShown = false
    }
}
