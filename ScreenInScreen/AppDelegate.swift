import Carbon.HIToolbox
import Cocoa

/// Owns the menu-bar item and ties the features together.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let statusMenu = NSMenu()

    private let mirror = MirrorController(displayID: DisplayHelper.selectable.first ?? CGMainDisplayID())
    private let presenter = PresenterController()
    private lazy var windowPicker = WindowPickerController(presenter: presenter, shortcuts: shortcuts)

    private lazy var toggleHotKey = GlobalHotKey { [weak self] in self?.mirror.toggleWindow() }
    private lazy var shortcuts = ShortcutRegistry { [weak self] slot in
        switch slot {
        case .pin: self?.togglePinned()
        case .focus: self?.focusHiddenWindow()
        case .freeze: self?.toggleFrozen()
        }
    }

    // Fallback for ⌥B, see `registerToggleHotKey`.
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var trustPollTimer: Timer?

    // MARK: lifecycle

    func applicationDidFinishLaunching(_ n: Notification) {
        // menu‑bar item: any click opens the menu
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "display", accessibilityDescription: "ScreenInScreen")
            button.toolTip = "ScreenInScreen"
        }
        statusMenu.delegate = self
        statusItem.menu = statusMenu

        mirror.showWindow()
        registerToggleHotKey()
        shortcuts.registerAll()
        ensureAccessibility()
    }

    func applicationWillTerminate(_ n: Notification) {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        trustPollTimer?.invalidate()
        trustPollTimer = nil
        presenter.setPinned(false)   // never leave windows parked in a corner
        presenter.stop()
        mirror.shutDown()
    }

    // MARK: accessibility (click-through and pinning need it)

    private func ensureAccessibility() {
        trustPollTimer?.invalidate()
        trustPollTimer = nil
        guard !Accessibility.trusted else { return }
        Accessibility.request()
        // TCC grants arrive without any notification — poll until they do so
        // click-through starts working the moment access is flipped on.
        trustPollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            guard Accessibility.trusted else { return }
            timer.invalidate()
            self?.trustPollTimer = nil
            self?.mirror.refreshForwarding()
        }
    }

    // MARK: menu

    /// Keep the menu off the audience's screen in Presenter Mode.
    func menuWillOpen(_ menu: NSMenu) { presenter.holdForMenu() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        statusMenu.removeAllItems()
        addItem("Show External Screen Preview  (\(ShortcutRegistry.togglePreview.display))",
                #selector(togglePreview), checked: mirror.isWindowVisible)
        statusMenu.addItem(.separator())

        for (index, id) in DisplayHelper.selectable.enumerated() {
            let item = addItem(DisplayHelper.name(for: id, idx: index), #selector(selectDisplay(_:)),
                               checked: id == mirror.currentDisplayID)
            item.representedObject = id as NSNumber
        }
        statusMenu.addItem(.separator())

        addItem("Presenter Mode (Mac → Monitor)", #selector(togglePresenter), checked: presenter.isActive)
        addItem("Settings…", #selector(showWindowPicker))
        addItem("Pin Windows", #selector(togglePinned), slot: .pin, checked: presenter.isPinned)
        addItem("Bring Hidden Window to Front", #selector(focusHiddenWindow), slot: .focus)
        // No action (greyed out) unless presenting — there's nothing to freeze.
        addItem("Freeze Audience Screen", presenter.isActive ? #selector(toggleFrozen) : nil,
                slot: .freeze, checked: presenter.isFrozen)
        statusMenu.addItem(.separator())

        addItem("Click Through to Monitor", #selector(toggleClickThrough), checked: mirror.clickThroughEnabled)
        if !Accessibility.trusted {
            addItem("Grant Accessibility Access…", #selector(grantAccessibility))
        }
        statusMenu.addItem(.separator())

        addItem("Quit ScreenInScreen", #selector(quit)).keyEquivalent = "q"
    }

    /// Appends an item to the menu; with a `slot`, its title shows the
    /// shortcut recorded there.
    @discardableResult
    private func addItem(_ title: String, _ action: Selector?, slot: ShortcutSlot? = nil,
                         checked: Bool = false) -> NSMenuItem {
        var title = title
        if let shortcut = slot.flatMap(shortcuts.shortcut(for:)) { title += "  (\(shortcut.display))" }
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.state = checked ? .on : .off
        statusMenu.addItem(item)
        return item
    }

    // MARK: menu and shortcut actions

    @objc private func togglePreview() { mirror.toggleWindow() }

    @objc private func selectDisplay(_ sender: NSMenuItem) {
        guard let number = sender.representedObject as? NSNumber else { return }
        let id = CGDirectDisplayID(truncating: number)
        mirror.switchDisplay(to: id)
        presenter.moveOutput(to: id)
    }

    @objc private func togglePresenter() {
        if presenter.isActive {
            presenter.stop()
            windowPicker.close()
            return
        }
        // Output goes to the display selected in the menu; if that is the
        // built-in screen itself, fall back to the first real external.
        var output = mirror.currentDisplayID
        if output == DisplayHelper.builtin {
            output = DisplayHelper.selectable.first(where: { $0 != DisplayHelper.builtin }) ?? output
        }
        presenter.start(on: output)
        if presenter.isActive { windowPicker.show() }
    }

    @objc private func showWindowPicker() { windowPicker.show() }

    /// Pinning moves the real windows aside via Accessibility — without it
    /// the copies would sit on top of windows that still catch every click.
    @objc private func togglePinned() {
        if presenter.isPinned {
            presenter.setPinned(false)
            return
        }
        guard Accessibility.trusted else {
            NSSound.beep()
            ensureAccessibility()
            return
        }
        guard !presenter.hiddenWindowIDs.isEmpty else {
            NSSound.beep()   // nothing ticked — nothing to pin
            return
        }
        presenter.setPinned(true)
    }

    /// Make a hidden (ticked) window the active one — just that window, not
    /// its app's other windows. With several ticked, each press moves on to
    /// the next one.
    @objc private func focusHiddenWindow() {
        guard Accessibility.trusted else {
            NSSound.beep()
            ensureAccessibility()
            return
        }
        // Pinned windows are parked off-screen behind a click-through copy —
        // activating one would send typing to a window that can't be seen.
        var ids = presenter.hiddenWindowIDs.subtracting(presenter.parkedWindowIDs).sorted()
        if let current = WindowFocus.focusedWindowID(), let index = ids.firstIndex(of: current) {
            ids = Array(ids[(index + 1)...] + ids[..<index])   // already there: next one
        }
        // Ticked windows that were closed since simply fail and are skipped.
        if !ids.contains(where: { WindowFocus.focus($0) }) { NSSound.beep() }
    }

    /// Hold the audience's picture on its current frame, or let it go live
    /// again. Only meaningful in Presenter Mode.
    @objc private func toggleFrozen() {
        guard presenter.isActive else {
            NSSound.beep()
            return
        }
        if presenter.isFrozen {
            presenter.setFrozen(false)
            return
        }
        var caption = "Frozen"
        if let shortcut = shortcuts.shortcut(for: .freeze) { caption += " — \(shortcut.display) to resume" }
        presenter.setFrozen(true, caption: caption)
    }

    @objc private func toggleClickThrough() {
        mirror.clickThroughEnabled.toggle()
        if mirror.clickThroughEnabled && !Accessibility.trusted { ensureAccessibility() }
    }

    @objc private func grantAccessibility() {
        Accessibility.request()
        Accessibility.openSettings()
        ensureAccessibility()   // (re)start polling for the grant
    }

    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: hotkey ⌥B

    private func registerToggleHotKey() {
        // A real system-wide hotkey: works without Accessibility access and
        // consumes the keystroke, so the frontmost app never gets a stray "∫".
        if toggleHotKey.register(ShortcutRegistry.togglePreview) { return }
        // Combination taken by another app — fall back to event monitors.
        // The global monitor only fires once the user grants Accessibility access;
        // the local monitor keeps the shortcut working while we are frontmost.
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            _ = self?.handleKeyDown(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyDown(event) ? nil : event
        }
    }

    /// True if the event was ⌥B and has been dealt with.
    private func handleKeyDown(_ event: NSEvent) -> Bool {
        guard event.keyCode == UInt16(kVK_ANSI_B),
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .option else { return false }
        mirror.toggleWindow()
        return true
    }
}
