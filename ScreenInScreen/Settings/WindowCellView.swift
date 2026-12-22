import Cocoa

/// Row cell that can be updated in place. Rebuilding cells (reloadData) while
/// the user is clicking kills the click mid-tracking — cells must be reused
/// and mutated, never replaced, when the row set hasn't changed.
final class WindowCellView: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("WindowCellView")
    private let check = FirstMouseButton()
    private let appIcon = NSImageView()
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.reuseID
        check.setButtonType(.switch)
        check.title = ""
        label.lineBreakMode = .byTruncatingTail
        label.font = .systemFont(ofSize: 12)

        // Fully determined layout: checkbox and icon keep their natural size,
        // the label absorbs all remaining width and truncates. With any slack
        // (e.g. a "≤" trailing pin) Auto Layout resolves an overlong title by
        // breaking the *leading* pin instead — shifting the checkbox out of
        // its clickable position.
        check.setContentCompressionResistancePriority(.required, for: .horizontal)
        check.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [check, appIcon, label])
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            appIcon.widthAnchor.constraint(equalToConstant: 18),
            appIcon.heightAnchor.constraint(equalToConstant: 18),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(with entry: WindowPickerController.Entry, hidden: Bool,
                   target: AnyObject?, action: Selector) {
        // The window ID travels on the button itself — resolving the row at
        // action time is fragile once rows have moved or reloaded.
        check.tag = Int(entry.windowID)
        check.target = target
        check.action = action
        let wanted: NSControl.StateValue = hidden ? .on : .off
        if check.state != wanted { check.state = wanted }
        appIcon.image = entry.icon
        let text = "\(entry.appName) — \(entry.title)" + (entry.isOnScreen ? "" : "  (not on screen)")
        if label.stringValue != text { label.stringValue = text }
        label.textColor = entry.isOnScreen ? .labelColor : .secondaryLabelColor
    }
}
