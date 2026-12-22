import Cocoa

/// Button (checkbox) that reacts to the first click while its window is not key.
/// The picker is a non-activating panel, which never becomes key for a
/// button click — a stock NSButton would swallow that click doing nothing.
final class FirstMouseButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { false }
}

/// Same first-click story as `FirstMouseButton`, for the transparency slider.
final class FirstMouseSlider: NSSlider {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { false }
}
