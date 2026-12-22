import Cocoa
import ScreenCaptureKit

/// Makes windows hidden from the audience look see-through on the presenter's
/// own (built-in) screen, so it's obvious at a glance what the room can't see.
///
/// macOS offers no public way to change another app's window alpha, so the
/// effect is composited: a click-through overlay sits *directly* above each
/// hidden window and shows, at partial opacity, what lies behind it — taken
/// from a capture of the built-in screen that already excludes the hidden
/// windows. Blending "window" with "what's behind the window" is exactly what
/// translucency looks like. All main-thread except the sample handler.
final class HiddenWindowVeil: NSObject, SCStreamOutput, SCStreamDelegate {
    var transparency: CGFloat = 0 {
        didSet { overlays.values.forEach { $0.window.alphaValue = transparency } }
    }

    private final class Overlay {
        let window: NSWindow
        /// Shows the whole built-in screen, positioned so that the part under
        /// the hidden window lines up; the window's bounds clip the rest.
        let backdrop = CALayer.forFrames()

        init(alpha: CGFloat, surface: IOSurface?) {
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
                              styleMask: .borderless, backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.ignoresMouseEvents = true   // every click lands on the real window
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.sharingType = .none         // never in any capture — no feedback loop
            window.alphaValue = alpha
            window.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]

            let view = NSView()
            view.wantsLayer = true
            view.layer?.masksToBounds = true
            backdrop.contents = surface
            view.layer?.addSublayer(backdrop)
            window.contentView = view
        }
    }

    private var overlays: [CGWindowID: Overlay] = [:]
    private var stream: SCStream?
    private var trackTimer: Timer?
    private var surface: IOSurface? {   // newest backdrop frame (main thread)
        didSet { overlays.values.forEach { $0.backdrop.contents = surface } }
    }

    /// The capture pauses once no veiled window has been on screen for a
    /// while (all closed, minimised or on another Space): filming the whole
    /// screen for nothing costs battery. The delay keeps short trips to
    /// another Space free of any flicker.
    private static let idleDelay: TimeInterval = 5
    private var idleSince: Date?
    private var isPaused = false
    /// The capture should start again: call `apply` with a fresh filter.
    var onResume: () -> Void = {}

    private let sampleQueue = DispatchQueue(label: "app.screeninscreen.veil", qos: .userInitiated)
    private lazy var relay = SurfaceRelay { [weak self] next in
        guard let self, self.stream != nil else { return }
        self.surface = next
    }

    // MARK: targets

    /// Windows to veil. Empty stops everything. Overlays exist as soon as this
    /// returns, so a capture filter built afterwards excludes them.
    func setTargets(_ ids: Set<CGWindowID>) {
        for (id, overlay) in overlays where !ids.contains(id) {
            overlay.window.orderOut(nil)
            overlays[id] = nil
        }
        for id in ids where overlays[id] == nil {
            overlays[id] = Overlay(alpha: transparency, surface: surface)
        }
        if overlays.isEmpty { stop() } else { startTracking() }
    }

    /// Capture filter of the built-in screen minus the hidden windows (and
    /// minus our own windows) — what's *behind* every hidden window.
    func apply(_ filter: SCContentFilter) {
        guard !overlays.isEmpty, !isPaused else { return }
        if let s = stream {
            s.updateContentFilter(filter) { [weak self] error in
                guard error != nil else { return }
                DispatchQueue.main.async {   // stream died — rebuild it
                    guard let self, self.stream === s else { return }
                    self.stream = nil
                    self.apply(filter)
                }
            }
            return
        }
        guard let source = DisplayHelper.builtin else { return }
        let s = SCStream(filter: filter, configuration: makeConfiguration(for: source), delegate: self)
        do {
            try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        } catch {
            NSLog("ScreenInScreen: veil stream error — %@", error.localizedDescription)
            return
        }
        stream = s
        s.startCapture { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let error {
                    NSLog("ScreenInScreen: veil capture failed — %@", error.localizedDescription)
                    if self.stream === s { self.stream = nil }
                } else if self.stream !== s {
                    s.stopCapture { _ in }   // stopped while starting up
                }
            }
        }
    }

    private func stop() {
        trackTimer?.invalidate()
        trackTimer = nil
        overlays.values.forEach { $0.window.orderOut(nil) }
        overlays = [:]
        idleSince = nil
        isPaused = false
        stopCapture()
    }

    private func stopCapture() {
        stream?.stopCapture { _ in }
        stream = nil
        surface = nil
    }

    private func makeConfiguration(for display: CGDirectDisplayID) -> SCStreamConfiguration {
        // Native pixels, so the backdrop maps 1:1 onto the real screen. No
        // cursor: the real one is right there already.
        let native = DisplayHelper.pixelSize(of: display)
        let cfg = SCStreamConfiguration(width: Int(native.width) & ~1, height: Int(native.height) & ~1,
                                        queueDepth: 4, showsCursor: false)
        // The display's own colour space: the backdrop must match the pixels
        // around it exactly, or the window's outline would show as a tint.
        if let name = CGDisplayCopyColorSpace(display).name {
            cfg.colorSpaceName = name
        }
        return cfg
    }

    // MARK: tracking

    private func startTracking() {
        guard trackTimer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.track() }
        RunLoop.main.add(t, forMode: .common)
        trackTimer = t
        track()
    }

    /// Follow each hidden window's position, level, Space and stacking order.
    private func track() {
        guard let source = DisplayHelper.builtin else { return }
        let displayRect = ScreenGeometry.flip(CGDisplayBounds(source))

        for (id, overlay) in overlays {
            let w = overlay.window
            // Not on screen: closed, minimised or on another Space.
            guard let target = WindowInfo.of(id), target.isOnScreen,
                  case let frame = ScreenGeometry.flip(target.bounds), frame.intersects(displayRect) else {
                if w.isVisible { w.orderOut(nil) }
                continue
            }

            if w.frame != frame { w.setFrame(frame, display: false) }
            let backdropFrame = displayRect.offsetBy(dx: -frame.minX, dy: -frame.minY)
            if overlay.backdrop.frame != backdropFrame { overlay.backdrop.frame = backdropFrame }

            let level = NSWindow.Level(rawValue: target.level)
            if w.level != level { w.level = level }
            // Left behind on another Space: re-ordering in moves it to this one.
            if w.isVisible && !w.isOnActiveSpace { w.orderOut(nil) }
            if !w.isVisible || !isDirectlyAbove(CGWindowID(w.windowNumber), id) {
                w.order(.above, relativeTo: Int(id))
            }
        }
        updatePause()
    }

    /// Pause the capture when it has been idle for long enough, resume it as
    /// soon as there is something to veil again.
    private func updatePause() {
        if overlays.values.contains(where: { $0.window.isVisible }) {
            idleSince = nil
            guard isPaused else { return }
            isPaused = false
            onResume()
        } else if let idleSince {
            guard !isPaused, -idleSince.timeIntervalSinceNow > Self.idleDelay else { return }
            isPaused = true
            stopCapture()
        } else {
            idleSince = Date()
        }
    }

    /// True when `target` is the very next on-screen window below `overlay`.
    /// Anything in between (the user clicked another window, or the hidden
    /// window was raised) means the overlay would be drawn over the wrong
    /// window — or under the right one.
    private func isDirectlyAbove(_ overlay: CGWindowID, _ target: CGWindowID) -> Bool {
        WindowInfo.below(overlay)?.first?.id == target
    }

    // MARK: SCStreamOutput / delegate

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        relay.handle(sb)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        NSLog("ScreenInScreen: veil stream stopped — %@", error.localizedDescription)
        // "Stop sharing" in the system UI is the user's decision — respect it.
        let userStopped = (error as? SCStreamError)?.code == .userStopped
        DispatchQueue.main.async { [weak self] in
            guard let self, self.stream === stream else { return }
            self.stream = nil
            self.surface = nil   // rather not see-through than showing a stale picture
            guard !userStopped else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.stream == nil, !self.overlays.isEmpty else { return }
                self.onResume()
            }
        }
    }
}
