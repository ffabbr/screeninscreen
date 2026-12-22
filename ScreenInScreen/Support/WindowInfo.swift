import CoreGraphics
import Foundation

/// What the window server reports about a window, whichever app owns it.
struct WindowInfo {
    let id: CGWindowID
    let ownerPID: pid_t
    let bounds: CGRect      // CG global coordinates
    let level: Int
    let isOnScreen: Bool    // false: minimised, hidden or on another Space

    private init?(_ info: [String: Any]) {
        guard let id = info[kCGWindowNumber as String] as? CGWindowID,
              let pid = info[kCGWindowOwnerPID as String] as? pid_t,
              let boundsInfo = info[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: boundsInfo) else { return nil }
        self.id = id
        ownerPID = pid
        self.bounds = bounds
        level = info[kCGWindowLayer as String] as? Int ?? 0
        isOnScreen = info[kCGWindowIsOnscreen as String] as? Bool ?? false
    }

    /// A single window, or nil if it no longer exists.
    static func of(_ id: CGWindowID) -> WindowInfo? {
        list(.optionIncludingWindow, relativeTo: id)?.first
    }

    /// Every window on screen, front to back. Nil if the list is unavailable.
    static func allOnScreen() -> [WindowInfo]? {
        list([.optionOnScreenOnly, .excludeDesktopElements], relativeTo: kCGNullWindowID)
    }

    /// The on-screen windows below `id`, front to back.
    static func below(_ id: CGWindowID) -> [WindowInfo]? {
        list([.optionOnScreenBelowWindow, .excludeDesktopElements], relativeTo: id)
    }

    private static func list(_ options: CGWindowListOption, relativeTo id: CGWindowID) -> [WindowInfo]? {
        (CGWindowListCopyWindowInfo(options, id) as? [[String: Any]])?.compactMap(WindowInfo.init)
    }
}
