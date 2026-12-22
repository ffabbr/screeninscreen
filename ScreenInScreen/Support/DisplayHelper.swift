import Cocoa

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

enum DisplayHelper {
    /// All attached displays (main first)
    static var active: [CGDirectDisplayID] {
        var cnt: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &cnt) == .success, cnt > 0 else { return [] }
        var list = [CGDirectDisplayID](repeating: 0, count: Int(cnt))
        guard CGGetActiveDisplayList(cnt, &list, &cnt) == .success else { return [] }
        return Array(list.prefix(Int(cnt)))
    }

    /// Prefer externals; fall back to main if none
    static var selectable: [CGDirectDisplayID] {
        let main = CGMainDisplayID()
        let externals = active.filter { $0 != main }
        return externals.isEmpty ? [main] : externals
    }

    /// Human‑readable name or generic fallback
    static func name(for id: CGDirectDisplayID, idx: Int) -> String {
        screen(for: id)?.localizedName ?? "Monitor \(idx + 1)"
    }

    /// The built-in panel, if present (nil in clamshell mode).
    static var builtin: CGDirectDisplayID? {
        active.first { CGDisplayIsBuiltin($0) != 0 }
    }

    /// True pixel resolution. CGDisplayBounds (and SCDisplay.width/height) are
    /// in *points* — capping a capture there discards half the detail of a
    /// HiDPI display.
    static func pixelSize(of id: CGDirectDisplayID) -> CGSize {
        if let mode = CGDisplayCopyDisplayMode(id),
           mode.pixelWidth > 0, mode.pixelHeight > 0 {
            return CGSize(width: mode.pixelWidth, height: mode.pixelHeight)
        }
        let b = CGDisplayBounds(id)
        return CGSize(width: max(b.width, 1), height: max(b.height, 1))
    }

    static func screen(for id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { $0.displayID == id }
    }
}
