import Cocoa

/// Spots windows the audience must never see the moment they appear: our own
/// (menus, panels, alerts — new windows aren't in the last capture filter)
/// and macOS's screenshot UI (the ⌘⇧4 selection overlay, the ⌘⇧5 toolbar,
/// the floating thumbnail), which comes from short-lived helper processes.
/// No notification announces either, so the on-screen windows are polled
/// (only while Presenter Mode is on).
final class PrivateWindowWatcher {
    /// Main thread, whenever `windowIDs` or `isSelecting` changes.
    var onChange: (() -> Void)?
    /// All on-screen windows of ours and of the screenshot tools.
    private(set) var windowIDs: Set<CGWindowID> = []
    /// A screenshot selection overlay covers the built-in screen (⌘⇧4, ⌘⇧5).
    private(set) var isSelecting = false

    private var timer: Timer?
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    /// pid → "is a screenshot tool". Matched by executable, not by owner
    /// name: that one is localised ("Bildschirmfoto", "Screenshot", …).
    private var toolPIDs: [pid_t: Bool] = [:]
    private static let toolExecutables: Set<String> = ["screencapture", "screencaptureui"]

    func start() {
        guard timer == nil else { return }
        // Common modes: keeps firing while a menu is being tracked.
        let t = Timer(timeInterval: 1.0 / 15, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        poll()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        toolPIDs.removeAll()
        guard !windowIDs.isEmpty || isSelecting else { return }
        windowIDs = []
        isSelecting = false
        onChange?()
    }

    private func isScreenshotTool(_ pid: pid_t) -> Bool {
        if let known = toolPIDs[pid] { return known }
        var buffer = [CChar](repeating: 0, count: 4096)
        let isTool = proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0
            && Self.toolExecutables.contains((String(cString: buffer) as NSString).lastPathComponent)
        if toolPIDs.count > 512 { toolPIDs.removeAll() }   // pids get reused
        toolPIDs[pid] = isTool
        return isTool
    }

    private func poll() {
        guard let source = DisplayHelper.builtin, let windows = WindowInfo.allOnScreen() else { return }
        let display = CGDisplayBounds(source)
        var ids = Set<CGWindowID>()
        var selecting = false
        for window in windows {
            if window.ownerPID == ownPID {
                ids.insert(window.id)
                continue
            }
            guard isScreenshotTool(window.ownerPID) else { continue }
            ids.insert(window.id)
            // The selection overlay spans the whole screen; the toolbar and
            // the thumbnail are small.
            let covered = window.bounds.intersection(display)
            if covered.width >= display.width * 0.9, covered.height >= display.height * 0.9 {
                selecting = true
            }
        }
        guard ids != windowIDs || selecting != isSelecting else { return }
        windowIDs = ids
        isSelecting = selecting
        onChange?()
    }
}
