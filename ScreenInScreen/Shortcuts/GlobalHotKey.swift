import Carbon.HIToolbox

private func hotKeyEventHandler(_ next: EventHandlerCallRef?, _ event: EventRef?,
                                _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                   EventParamType(typeEventHotKeyID), nil,
                                   MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
    guard status == noErr else { return status }
    GlobalHotKey.fire(hotKeyID.id)
    return noErr
}

/// A true system-wide hotkey (Carbon `RegisterEventHotKey`). Unlike an
/// NSEvent global monitor it needs no Accessibility access, and it *consumes*
/// the keystroke — the frontmost app never sees it.
final class GlobalHotKey {
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var nextID: UInt32 = 1
    private static var handlerInstalled = false

    private let id: UInt32
    private var ref: EventHotKeyRef?

    init(action: @escaping () -> Void) {
        id = Self.nextID
        Self.nextID += 1
        Self.handlers[id] = action
        Self.installHandlerOnce()
    }

    deinit {
        unregister()
        Self.handlers[id] = nil
    }

    fileprivate static func fire(_ id: UInt32) { handlers[id]?() }

    private static func installHandlerOnce() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), hotKeyEventHandler, 1, &spec, nil, nil)
    }

    /// Replaces any previous binding. False if the combination is taken
    /// (another app registered it first).
    @discardableResult
    func register(_ shortcut: KeyShortcut) -> Bool {
        unregister()
        let hotKeyID = EventHotKeyID(signature: OSType(0x5349_5348), id: id)   // 'SISH'
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.carbonModifiers, hotKeyID,
                                         GetApplicationEventTarget(), 0, &ref)
        if status != noErr {
            NSLog("ScreenInScreen: could not register hotkey %@ (%d)", shortcut.display, status)
            ref = nil
        }
        return status == noErr
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }
}
