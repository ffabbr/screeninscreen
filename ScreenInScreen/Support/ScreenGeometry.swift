import Cocoa

/// Coordinate and layout maths shared by everything that places windows,
/// frames or clicks on a screen.
enum ScreenGeometry {
    /// Converts between CG global coordinates (origin at the *top-left* of the
    /// primary display, y growing downward: CGEvent, CGWindowList, CGDisplay,
    /// Accessibility) and Cocoa's (bottom-left, y growing upward: NSWindow,
    /// NSScreen). The conversion is its own inverse, so it works both ways.
    static func flip(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryDisplayHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func flip(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: primaryDisplayHeight - point.y)
    }

    private static var primaryDisplayHeight: CGFloat { CGDisplayBounds(CGMainDisplayID()).height }

    /// The aspect-fit rect of an image of `size` centred inside `bounds`,
    /// snapped to the device pixel grid (`scale` pixels per point). Fractional
    /// edges would smear every frame across neighbouring pixels no matter how
    /// sharp the capture is.
    static func aspectFit(_ size: CGSize, in bounds: NSRect, scale: CGFloat) -> NSRect {
        guard bounds.width > 1, bounds.height > 1 else { return bounds }
        let fit = min(bounds.width / size.width, bounds.height / size.height)
        let width = size.width * fit
        let height = size.height * fit
        // Width/height snap to *even* pixel counts so the capture (which video
        // encoders want even-sized) can match the layer exactly, pixel for pixel.
        return NSRect(x: ((bounds.midX - width / 2) * scale).rounded() / scale,
                      y: ((bounds.midY - height / 2) * scale).rounded() / scale,
                      width: (width * scale / 2).rounded() * 2 / scale,
                      height: (height * scale / 2).rounded() * 2 / scale)
    }
}
