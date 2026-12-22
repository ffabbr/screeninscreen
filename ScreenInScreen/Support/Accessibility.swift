import Cocoa

enum Accessibility {
    static var trusted: Bool { AXIsProcessTrusted() }

    /// Shows the system's one-time Accessibility prompt if not yet trusted.
    static func request() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(opts)
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
