import Cocoa

/// Private but long-stable (Rectangle, yabai, AeroSpace rely on it): the only
/// reliable bridge from an Accessibility window element to its CGWindowID.
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

/// Accessibility-side operations on a single window of another app.
enum WindowFocus {
    /// The Accessibility element for a CGWindowID. Only finds windows on the
    /// current Space — Accessibility doesn't list the others.
    static func element(pid: pid_t, windowID: CGWindowID) -> AXUIElement? {
        guard let windows = attribute(kAXWindowsAttribute, of: application(pid)) as? [AXUIElement],
              let window = windows.first(where: { self.windowID(of: $0) == windowID }) else { return nil }
        limitWait(for: window)
        return window
    }

    /// The window that currently has keyboard focus, system-wide.
    static func focusedWindowID() -> CGWindowID? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let window = attribute(kAXFocusedWindowAttribute, of: application(pid)),
              CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        return windowID(of: window as! AXUIElement)
    }

    /// Bring one window to the front and make it the active one, leaving the
    /// app's other windows where they are. False if the window is gone (or
    /// can't be reached through Accessibility).
    static func focus(_ windowID: CGWindowID) -> Bool {
        guard let pid = WindowInfo.of(windowID)?.ownerPID,
              let window = element(pid: pid, windowID: windowID) else { return false }

        if attribute(kAXMinimizedAttribute, of: window) as? Bool == true {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        // Make it the app's main window and raise it *before* activating:
        // activation without `.activateAllWindows` brings only the main/key
        // window forward — exactly the one we just chose.
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        if NSRunningApplication(processIdentifier: pid)?.activate(options: []) != true {
            AXUIElementSetAttributeValue(application(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
        return true
    }

    // MARK: Accessibility plumbing

    private static func application(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        limitWait(for: app)
        return app
    }

    /// An app that hangs must not freeze us for AX's default 6 s. Applies to
    /// this one element only, so every element we talk to needs it.
    private static func limitWait(for element: AXUIElement) {
        AXUIElementSetMessagingTimeout(element, 1)
    }

    private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func windowID(of element: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        guard _AXUIElementGetWindow(element, &id) == .success, id != 0 else { return nil }
        return id
    }
}
