import Carbon.HIToolbox

/// The shortcuts the user can record in the Hidden Windows panel.
enum ShortcutSlot: Int, CaseIterable {
    case pin     // pin the hidden windows on top, click-through
    case focus   // bring a hidden window to the front
    case freeze  // freeze / unfreeze the audience's picture

    fileprivate var defaultsKey: String {
        switch self {
        case .pin: return "PinHiddenWindowsShortcut"
        case .focus: return "FocusHiddenWindowShortcut"
        case .freeze: return "FreezeAudienceShortcut"
        }
    }
}

/// Stores the recorded shortcuts and keeps their global hotkeys registered.
final class ShortcutRegistry {
    /// ⌥B toggles the preview. Fixed, so it can't be recorded for a slot.
    static let togglePreview = KeyShortcut(keyCode: UInt32(kVK_ANSI_B),
                                           carbonModifiers: UInt32(optionKey), display: "⌥B")

    private let hotKeys: [ShortcutSlot: GlobalHotKey]

    /// `action` runs on the main thread whenever a slot's shortcut is pressed.
    init(action: @escaping (ShortcutSlot) -> Void) {
        hotKeys = Dictionary(uniqueKeysWithValues: ShortcutSlot.allCases.map { slot in
            (slot, GlobalHotKey { action(slot) })
        })
    }

    /// The recorded shortcut for a slot, if any.
    func shortcut(for slot: ShortcutSlot) -> KeyShortcut? { KeyShortcut.load(slot.defaultsKey) }

    /// Activate every recorded shortcut.
    func registerAll() {
        for (slot, hotKey) in hotKeys {
            if let shortcut = shortcut(for: slot) { hotKey.register(shortcut) }
        }
    }

    /// Deactivate them all — while recording, pressing a current combination
    /// must not trigger it.
    func unregisterAll() { hotKeys.values.forEach { $0.unregister() } }

    /// Record a new shortcut (nil: clear it). False if it couldn't be bound:
    /// another app has it, or it already does something else here.
    func assign(_ shortcut: KeyShortcut?, to slot: ShortcutSlot) -> Bool {
        if let shortcut {
            let others = ShortcutSlot.allCases.filter { $0 != slot }.compactMap(self.shortcut(for:))
            guard !(others + [Self.togglePreview]).contains(where: { $0.sameKeys(as: shortcut) }),
                  hotKeys[slot]?.register(shortcut) == true else { return false }
        } else {
            hotKeys[slot]?.unregister()
        }
        KeyShortcut.save(shortcut, slot.defaultsKey)
        return true
    }
}
