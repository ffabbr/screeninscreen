import Cocoa
import ScreenCaptureKit

/// Pins windows "on top, click-through": the window stays visible where it
/// was, floats above everything, and every click lands on whatever is behind
/// it — as if it weren't there.
///
/// No public API can raise another app's window to a floating level or make
/// it ignore the mouse, so the pinned window is a *live copy*: a floating,
/// click-through overlay of ours shows a capture of the real window, while
/// the real window is parked in a screen corner (all but one point off-screen)
/// out of the way of clicks. Unpinning moves it back. Main thread only.
final class WindowPinner {
    var alpha: CGFloat = 1 {
        didSet { pins.values.forEach { $0.overlay.alphaValue = alpha } }
    }
    /// Fired whenever a window was parked or came back.
    var onChange: () -> Void = {}

    /// Windows currently parked behind a pinned copy.
    var parkedIDs: Set<CGWindowID> { Set(pins.filter { $0.value.isParked }.keys) }

    private var pins: [CGWindowID: Pin] = [:]

    /// Windows to pin. Windows not on screen right now (minimised, other
    /// Space) are skipped; anything dropped from the set is put back.
    func setTargets(_ ids: Set<CGWindowID>) {
        var changed = false
        for (id, pin) in pins where !ids.contains(id) {
            changed = changed || pin.isParked
            pin.release()
            pins[id] = nil
        }
        for id in ids where pins[id] == nil {
            guard let pin = Pin(windowID: id, alpha: alpha) else { continue }
            pin.onParked = { [weak self] in self?.onChange() }
            pin.onGone = { [weak self, weak pin] in
                guard let self, let pin, self.pins[id] === pin else { return }
                self.pins[id] = nil
                self.onChange()
            }
            pins[id] = pin
        }
        if changed { onChange() }
    }
}

/// One pinned window: its floating copy and the parked original.
private final class Pin: NSObject, SCStreamOutput, SCStreamDelegate {
    let windowID: CGWindowID
    let overlay: NSWindow
    private(set) var isParked = false
    var onParked: () -> Void = {}
    var onGone: () -> Void = {}

    private let element: AXUIElement
    private let home: CGPoint          // original top-left, CG global coordinates
    private let size: CGSize
    private let content = CALayer.forFrames()
    private var stream: SCStream?
    private var released = false
    private let sampleQueue = DispatchQueue(label: "app.screeninscreen.pin", qos: .userInitiated)
    private lazy var relay = SurfaceRelay { [weak self] surface in self?.show(surface) }

    init?(windowID: CGWindowID, alpha: CGFloat) {
        guard let info = WindowInfo.of(windowID), info.isOnScreen,
              let element = WindowFocus.element(pid: info.ownerPID, windowID: windowID)
        else { return nil }

        self.windowID = windowID
        self.element = element
        home = info.bounds.origin
        size = info.bounds.size

        let frame = ScreenGeometry.flip(info.bounds)
        overlay = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        overlay.isOpaque = false
        overlay.backgroundColor = .clear       // rounded corners stay rounded
        overlay.hasShadow = false
        overlay.ignoresMouseEvents = true      // the whole point: clicks go behind
        overlay.isReleasedWhenClosed = false
        overlay.animationBehavior = .none
        overlay.sharingType = .none            // still hidden from the audience
        overlay.level = .floating              // above whatever becomes active
        overlay.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
        overlay.alphaValue = alpha

        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        content.frame = view.bounds
        content.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer?.addSublayer(content)
        overlay.contentView = view

        super.init()
        startCapture(scale: NSScreen.screens.first { $0.frame.intersects(frame) }?.backingScaleFactor ?? 2)
    }

    // MARK: capture

    private func startCapture(scale: CGFloat) {
        Task { @MainActor [weak self] in
            let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let self, !self.released else { return }
            guard let scWindow = content?.windows.first(where: { $0.windowID == self.windowID }) else {
                self.fail("window not capturable")
                return
            }
            let cfg = SCStreamConfiguration(width: Int((self.size.width * scale).rounded()),
                                            height: Int((self.size.height * scale).rounded()),
                                            queueDepth: 4, showsCursor: false)
            cfg.scalesToFit = true
            if #available(macOS 14.0, *) {
                cfg.ignoreShadowsSingleWindow = true      // frame == window bounds
                cfg.captureResolution = .best
            }
            let s = SCStream(filter: SCContentFilter(desktopIndependentWindow: scWindow),
                             configuration: cfg, delegate: self)
            do {
                try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.sampleQueue)
                self.stream = s
                try await s.startCapture()
            } catch {
                self.fail(error.localizedDescription)
                return
            }
            if self.released { try? await s.stopCapture() }
        }
    }

    /// First frame: put the copy exactly over the real window, *then* move
    /// the real one away — the swap is invisible.
    private func show(_ surface: IOSurface) {
        guard !released, stream != nil else { return }
        content.contents = surface
        guard !isParked else { return }
        overlay.orderFrontRegardless()
        guard move(to: Self.parkingOrigin(for: size)) else {
            fail("could not move window")
            return
        }
        isParked = true
        onParked()
    }

    /// Bottom-right (else bottom-left) corner of a display where the parked
    /// window overlaps no *other* display. macOS won't let a window leave the
    /// screens entirely; the remaining one-point sliver also keeps the app
    /// treating the window as visible, so it keeps rendering — and the copy
    /// stays live.
    private static func parkingOrigin(for size: CGSize) -> CGPoint {
        let displays = DisplayHelper.active.map { CGDisplayBounds($0) }
        let preferred = DisplayHelper.builtin.map { [CGDisplayBounds($0)] } ?? []
        for d in preferred + displays {
            for origin in [CGPoint(x: d.maxX - 1, y: d.maxY - 1),
                           CGPoint(x: d.minX - size.width + 1, y: d.maxY - 1)] {
                let rect = CGRect(origin: origin, size: size)
                if !displays.contains(where: { $0 != d && $0.intersects(rect) }) { return origin }
            }
        }
        let d = displays.first ?? .zero
        return CGPoint(x: d.maxX - 1, y: d.maxY - 1)
    }

    private func move(to point: CGPoint) -> Bool {
        var p = point
        guard let value = AXValueCreate(.cgPoint, &p) else { return false }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value) == .success
    }

    // MARK: teardown

    /// Put the real window back and drop the copy.
    func release() {
        guard !released else { return }
        released = true
        if let s = stream {
            stream = nil
            s.stopCapture { _ in }
        }
        if isParked {
            isParked = false
            _ = move(to: home)
        }
        // A beat later, so the real window has redrawn under the copy.
        let overlay = self.overlay
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { overlay.orderOut(nil) }
    }

    private func fail(_ reason: String) {
        NSLog("ScreenInScreen: could not pin window %u — %@", windowID, reason)
        release()
        onGone()
    }

    // MARK: SCStreamOutput / delegate

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        relay.handle(sb)
    }

    /// Typically: the window was closed.
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.stream === stream else { return }
            self.stream = nil
            self.fail(error.localizedDescription)
        }
    }
}
