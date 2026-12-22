import Cocoa

/// Small always-on-top thumbnail of the frozen audience picture, anchored in
/// the bottom-left corner of the presenter's own screen. Purely a reminder:
/// it never takes clicks and never shows up in any capture of ours.
final class FreezePreview {
    private static let width: CGFloat = 240
    private static let margin: CGFloat = 16

    private let panel: NSPanel
    private let imageLayer = CALayer.forFrames(gravity: .resizeAspect)   // letterboxed like the output
    private let caption = NSTextField(labelWithString: "")

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 135),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false   // we're almost never the active app
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true   // never in the way of the presenter
        // Just above the .floating preview mirror and pinned window copies.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.sharingType = .none

        let view = NSView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 135))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        view.layer?.cornerRadius = 8
        view.layer?.masksToBounds = true
        view.layer?.borderWidth = 1
        view.layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor

        imageLayer.frame = view.bounds
        imageLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        imageLayer.minificationFilter = .trilinear
        view.layer?.addSublayer(imageLayer)

        // Red "frozen" badge in the top-left corner.
        let badge = NSView()
        badge.wantsLayer = true
        badge.layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.9).cgColor
        badge.layer?.cornerRadius = 4
        badge.translatesAutoresizingMaskIntoConstraints = false
        caption.font = .systemFont(ofSize: 10, weight: .semibold)
        caption.textColor = .white
        caption.lineBreakMode = .byTruncatingTail
        caption.translatesAutoresizingMaskIntoConstraints = false
        caption.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        badge.addSubview(caption)
        view.addSubview(badge)
        NSLayoutConstraint.activate([
            caption.leadingAnchor.constraint(equalTo: badge.leadingAnchor, constant: 5),
            caption.trailingAnchor.constraint(equalTo: badge.trailingAnchor, constant: -5),
            caption.topAnchor.constraint(equalTo: badge.topAnchor, constant: 2),
            caption.bottomAnchor.constraint(equalTo: badge.bottomAnchor, constant: -2),
            badge.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            badge.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            badge.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -6),
        ])
        panel.contentView = view
    }

    /// Show `image` (a layer's contents) at the aspect ratio of `aspect`,
    /// in the bottom-left corner of `screen`. Safe to call again to update.
    func show(image: Any?, aspect: CGSize, caption text: String, on screen: NSScreen) {
        let ratio = aspect.width > 0 && aspect.height > 0 ? aspect.height / aspect.width : 9.0 / 16.0
        let size = NSSize(width: Self.width, height: (Self.width * ratio).rounded())
        // visibleFrame keeps clear of the Dock and the menu bar.
        let area = screen.visibleFrame
        panel.setFrame(NSRect(x: area.minX + Self.margin, y: area.minY + Self.margin,
                              width: size.width, height: size.height), display: true)
        imageLayer.contents = image
        caption.stringValue = text
        panel.orderFrontRegardless()
    }

    func hide() {
        panel.orderOut(nil)
        imageLayer.contents = nil   // don't pin the frozen frame in memory
    }
}
