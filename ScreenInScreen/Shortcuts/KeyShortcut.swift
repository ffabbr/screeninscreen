import Carbon.HIToolbox
import Cocoa

/// A user-recorded key combination, stored in UserDefaults.
struct KeyShortcut: Equatable {
    let keyCode: UInt32
    let carbonModifiers: UInt32
    let display: String          // e.g. "⌃⌥P", captured at record time

    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
        kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
        kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14",
        kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18",
        kVK_F19: "F19", kVK_F20: "F20",
    ]
    private static let namedKeys: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
    ]

    /// Nil for combinations that would clash with ordinary typing: a plain
    /// letter or a ⇧-letter must not become a global hotkey. Function keys
    /// are fine on their own — handy on a presentation remote.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let code = Int(event.keyCode)
        let isFunctionKey = Self.functionKeys[code] != nil
        guard isFunctionKey || !flags.intersection([.command, .option, .control]).isEmpty else { return nil }

        let key: String
        if let name = Self.functionKeys[code] ?? Self.namedKeys[code] {
            key = name
        } else if let chars = event.characters(byApplyingModifiers: []), !chars.isEmpty,
                  !chars.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            key = chars.uppercased()
        } else {
            return nil
        }

        var symbols = ""
        var carbon: UInt32 = 0
        if flags.contains(.control) { symbols += "⌃"; carbon |= UInt32(controlKey) }
        if flags.contains(.option)  { symbols += "⌥"; carbon |= UInt32(optionKey) }
        if flags.contains(.shift)   { symbols += "⇧"; carbon |= UInt32(shiftKey) }
        if flags.contains(.command) { symbols += "⌘"; carbon |= UInt32(cmdKey) }
        self.init(keyCode: UInt32(code), carbonModifiers: carbon, display: symbols + key)
    }

    init(keyCode: UInt32, carbonModifiers: UInt32, display: String) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
        self.display = display
    }

    /// Same physical combination (the display string is irrelevant).
    func sameKeys(as other: KeyShortcut) -> Bool {
        keyCode == other.keyCode && carbonModifiers == other.carbonModifiers
    }

    static func load(_ key: String) -> KeyShortcut? {
        guard let d = UserDefaults.standard.dictionary(forKey: key),
              let code = d["keyCode"] as? Int, let mods = d["modifiers"] as? Int,
              let display = d["display"] as? String else { return nil }
        return KeyShortcut(keyCode: UInt32(code), carbonModifiers: UInt32(mods), display: display)
    }

    static func save(_ shortcut: KeyShortcut?, _ key: String) {
        guard let s = shortcut else { UserDefaults.standard.removeObject(forKey: key); return }
        UserDefaults.standard.set(["keyCode": Int(s.keyCode), "modifiers": Int(s.carbonModifiers),
                                   "display": s.display], forKey: key)
    }
}
