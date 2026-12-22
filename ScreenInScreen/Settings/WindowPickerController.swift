import Carbon.HIToolbox
import Cocoa
import ScreenCaptureKit

/// Floating checklist of the windows on screen; ticked ones are hidden from
/// the presenter mirror. The panel itself is non-activating (clicks don't
/// yank focus from the app being presented) and uncapturable.
final class WindowPickerController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    struct Entry {
        let windowID: CGWindowID
        let appName: String
        let title: String
        let icon: NSImage?
        let isOnScreen: Bool   // false: minimised or on another Space
    }

    private let presenter: PresenterController
    private let shortcuts: ShortcutRegistry

    private var entries: [Entry] = []
    private let table = NSTableView()
    private let transparencySlider = FirstMouseSlider()
    private let transparencyValue = NSTextField(labelWithString: "")
    private var shortcutButtons: [ShortcutSlot: FirstMouseButton] = [:]
    private var recordingSlot: ShortcutSlot?
    private var recordingMonitor: Any?
    private var refreshTimer: Timer?
    private var panelBuilt = false

    init(presenter: PresenterController, shortcuts: ShortcutRegistry) {
        self.presenter = presenter
        self.shortcuts = shortcuts
        super.init()
    }

    // MARK: panel

    private lazy var panel: NSPanel = {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 470),
                        styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.title = "Hidden Windows"
        p.isReleasedWhenClosed = false
        // Above the .floating preview window: if the preview overlapped the
        // panel, clicks in the overlap would hit the preview and be forwarded
        // to the monitor instead of ticking the checkbox.
        p.level = .modalPanel
        p.sharingType = .none   // never visible to the audience
        p.delegate = self
        p.minSize = NSSize(width: 300, height: 240)

        p.contentView = makeContentView()
        if !p.setFrameUsingName("ScreenInScreenPicker") { p.center() }
        p.setFrameAutosaveName("ScreenInScreenPicker")
        panelBuilt = true
        return p
    }()

    private func makeContentView() -> NSView {
        let hint = NSTextField(wrappingLabelWithString:
            "Ticked windows are hidden from the audience and look see-through on your screen. The list refreshes automatically.")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor

        let list = makeWindowList()
        let content = NSView()
        content.addSubview(list)
        list.translatesAutoresizingMaskIntoConstraints = false

        // The rows above the list, each with its distance to the one before.
        let rows: [(view: NSView, spacing: CGFloat)] = [
            (hint, 10),
            (makeTransparencyRow(), 8),
            (makeShortcutRow(title: "Pin on top, click-through:", slot: .pin), 6),
            (makeShortcutRow(title: "Bring to front:", slot: .focus), 6),
            (makeShortcutRow(title: "Freeze audience screen:", slot: .freeze), 6),
        ]
        var top = content.topAnchor
        for (view, spacing) in rows {
            content.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: top, constant: spacing),
                view.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
                view.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            ])
            top = view.bottomAnchor
        }
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: top, constant: 8),
            list.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        return content
    }

    /// How see-through hidden windows look on *your* screen. The audience is
    /// unaffected either way — for them the windows are simply gone.
    private func makeTransparencyRow() -> NSView {
        let title = NSTextField(labelWithString: "See-through on your screen:")
        title.font = .systemFont(ofSize: 11)
        title.setContentHuggingPriority(.required, for: .horizontal)
        title.setContentCompressionResistancePriority(.required, for: .horizontal)

        transparencySlider.minValue = 0
        transparencySlider.maxValue = Double(PresenterController.maxHiddenWindowTransparency)
        transparencySlider.isContinuous = true
        transparencySlider.controlSize = .small
        transparencySlider.target = self
        transparencySlider.action = #selector(transparencyChanged(_:))
        transparencySlider.setContentHuggingPriority(.defaultLow, for: .horizontal)

        transparencyValue.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        transparencyValue.textColor = .secondaryLabelColor
        transparencyValue.alignment = .right
        transparencyValue.widthAnchor.constraint(equalToConstant: 34).isActive = true

        return makeRow([title, transparencySlider, transparencyValue])
    }

    private func makeShortcutRow(title: String, slot: ShortcutSlot) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11)
        label.setContentHuggingPriority(.required, for: .horizontal)

        let button = FirstMouseButton()
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = .systemFont(ofSize: 11)
        button.tag = slot.rawValue
        button.target = self
        button.action = #selector(shortcutButtonClicked(_:))
        button.toolTip = "Click, then press the shortcut. ⌫ removes it, Esc cancels."
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 110).isActive = true
        shortcutButtons[slot] = button

        return makeRow([label, button, NSView()])
    }

    private func makeRow(_ views: [NSView]) -> NSStackView {
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.spacing = 8
        return row
    }

    private func makeWindowList() -> NSScrollView {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("window"))
        // The single column must always span the table, whatever the panel
        // width — cells are laid out against the column width, not the panel.
        column.resizingMask = .autoresizingMask
        column.minWidth = 120
        column.maxWidth = 100_000
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.rowHeight = 26
        table.style = .inset
        table.dataSource = self
        table.delegate = self

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        return scroll
    }

    func show() {
        panel.orderFront(nil)
        transparencySlider.doubleValue = Double(presenter.hiddenWindowTransparency)
        updateTransparencyLabel()
        updateShortcutButtons()
        refresh()
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func close() { if panelBuilt { panel.close() } }

    func windowWillClose(_ n: Notification) {
        refreshTimer?.invalidate()
        refreshTimer = nil
        stopRecording()
    }

    func windowDidResignKey(_ n: Notification) { stopRecording() }

    // MARK: shortcut recording

    @objc private func shortcutButtonClicked(_ sender: NSButton) {
        guard let slot = ShortcutSlot(rawValue: sender.tag) else { return }
        let wasRecordingThis = recordingSlot == slot
        stopRecording()                       // also ends the other slot's recording
        if !wasRecordingThis { startRecording(slot) }
    }

    private func startRecording(_ slot: ShortcutSlot) {
        recordingSlot = slot
        shortcuts.unregisterAll()   // or the current one would fire instead of being recorded
        // A non-activating panel can still take keyboard focus — without
        // pulling the presented app out of the foreground.
        panel.makeKey()
        recordingMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.record(event)
            return nil   // swallow: nothing else should react while recording
        }
        updateShortcutButtons()
    }

    private func record(_ event: NSEvent) {
        guard let slot = recordingSlot else { return }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch Int(event.keyCode) {
        case kVK_Escape:
            stopRecording()
        case kVK_Delete where flags.isEmpty, kVK_ForwardDelete where flags.isEmpty:
            _ = shortcuts.assign(nil, to: slot)
            stopRecording()
        default:
            // Plain keys would hijack normal typing system-wide.
            guard let shortcut = KeyShortcut(event: event), shortcuts.assign(shortcut, to: slot) else {
                NSSound.beep()
                return   // keep listening for a usable combination
            }
            stopRecording()
        }
    }

    private func stopRecording() {
        guard let monitor = recordingMonitor else { return }
        NSEvent.removeMonitor(monitor)
        recordingMonitor = nil
        recordingSlot = nil
        shortcuts.registerAll()
        updateShortcutButtons()
    }

    private func updateShortcutButtons() {
        for (slot, button) in shortcutButtons {
            button.title = recordingSlot == slot ? "Type shortcut…"
                : shortcuts.shortcut(for: slot)?.display ?? "Set Shortcut"
        }
    }

    // MARK: window list

    /// Never move rows around under the user's hands: no periodic refresh
    /// while a mouse button is down or the cursor is over the panel (except
    /// for the very first population).
    private var isUserBusy: Bool {
        guard !entries.isEmpty else { return false }
        return NSEvent.pressedMouseButtons != 0
            || (panel.isVisible && panel.frame.contains(NSEvent.mouseLocation))
    }

    private func refresh() {
        guard !isUserBusy else { return }
        Task { @MainActor [weak self] in
            // All windows, not just visible ones — a minimised window must be
            // hideable *before* it reappears on stage.
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false),
                  let self, !self.isUserBusy   // the cursor may have arrived meanwhile
            else { return }
            self.show(Self.entries(from: content.windows))
        }
    }

    /// The real, user-facing windows among `windows`, sorted by app and title.
    private static func entries(from windows: [SCWindow]) -> [Entry] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return windows.compactMap { window -> Entry? in
            // No menu bar items, no system chrome (layer ≠ 0), no untitled
            // utility surfaces, not us.
            guard let app = window.owningApplication, app.processID != ownPID,
                  window.windowLayer == 0,
                  let title = window.title, !title.isEmpty,
                  window.frame.width >= 60, window.frame.height >= 40 else { return nil }
            let running = NSRunningApplication(processIdentifier: app.processID)
            // Off-screen windows are noisy (apps keep invisible titled
            // windows around) — list them only for ordinary Dock apps.
            if !window.isOnScreen, running?.activationPolicy != .regular { return nil }
            return Entry(windowID: window.windowID, appName: app.applicationName, title: title,
                         icon: running?.icon, isOnScreen: window.isOnScreen)
        }
        .sorted {
            $0.appName == $1.appName ? $0.title < $1.title
                                     : $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending
        }
    }

    private func show(_ fresh: [Entry]) {
        let sameRows = fresh.map(\.windowID) == entries.map(\.windowID)
        entries = fresh
        guard sameRows else {
            table.reloadData()
            return
        }
        // Title/icon updates only — mutate cells in place so clicks being
        // tracked and the scroll position survive untouched.
        for row in fresh.indices {
            if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? WindowCellView {
                configure(cell, row: row)
            }
        }
    }

    private func configure(_ cell: WindowCellView, row: Int) {
        let entry = entries[row]
        cell.configure(with: entry, hidden: presenter.hiddenWindowIDs.contains(entry.windowID),
                       target: self, action: #selector(checkboxToggled(_:)))
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < entries.count else { return nil }
        let cell = tableView.makeView(withIdentifier: WindowCellView.reuseID, owner: nil) as? WindowCellView
            ?? WindowCellView()
        configure(cell, row: row)
        return cell
    }

    // MARK: controls

    @objc private func checkboxToggled(_ sender: NSButton) {
        var ids = presenter.hiddenWindowIDs
        if sender.state == .on { ids.insert(CGWindowID(sender.tag)) } else { ids.remove(CGWindowID(sender.tag)) }
        presenter.setHidden(ids)
    }

    @objc private func transparencyChanged(_ sender: NSSlider) {
        // Snap to whole percent so the label and the stored value agree.
        let value = (sender.doubleValue * 100).rounded() / 100
        presenter.hiddenWindowTransparency = CGFloat(value)
        updateTransparencyLabel()
    }

    private func updateTransparencyLabel() {
        let percent = Int((transparencySlider.doubleValue * 100).rounded())
        transparencyValue.stringValue = percent == 0 ? "Off" : "\(percent)%"
    }
}
