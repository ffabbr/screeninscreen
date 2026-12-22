import Cocoa

/// Everything needed to translate mouse events over the preview into events on
/// the mirrored display. Captured once when a gesture begins so the mapping
/// stays stable even if the window moves or the mirrored display changes
/// mid-drag. All rects are in CG global coordinates.
struct ForwardTarget {
    let imageRect: CGRect      // the aspect-fit image area inside the preview
    let displayBounds: CGRect  // the mirrored display

    /// Display points travelled per preview point — a drag across the small
    /// preview must sweep the whole monitor.
    var scale: CGPoint {
        CGPoint(x: displayBounds.width / imageRect.width,
                y: displayBounds.height / imageRect.height)
    }

    func remotePoint(for local: CGPoint) -> CGPoint {
        CGPoint(x: displayBounds.minX + (local.x - imageRect.minX) / imageRect.width * displayBounds.width,
                y: displayBounds.minY + (local.y - imageRect.minY) / imageRect.height * displayBounds.height)
    }

    func localPoint(for remote: CGPoint) -> CGPoint {
        CGPoint(x: imageRect.minX + (remote.x - displayBounds.minX) / displayBounds.width * imageRect.width,
                y: imageRect.minY + (remote.y - displayBounds.minY) / displayBounds.height * imageRect.height)
    }

    /// Keep the point on the display — one point shy of the far edges so
    /// hit-testing can never spill onto a neighbouring display.
    func clamp(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, displayBounds.minX), displayBounds.maxX - 1),
                y: min(max(p.y, displayBounds.minY), displayBounds.maxY - 1))
    }
}

private func mouseForwarderCallback(proxy: CGEventTapProxy, type: CGEventType,
                                    event: CGEvent, refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<MouseForwarder>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
}

/// Redirects physical mouse events that land on the preview onto the mirrored
/// display by rewriting their location inside a HID-level event tap.
///
/// Relocating the *real* event stream — instead of swallowing it and posting a
/// synthetic one — means click counts (double-click), modifier flags, momentum
/// scrolling and the window server's drag tracking all keep working, and there
/// is never a second, conflicting notion of the button state.
final class MouseForwarder {
    /// Returns a mapping when the given CG-global point should be forwarded.
    var targetProvider: (CGPoint) -> ForwardTarget? = { _ in nil }

    /// Whether forwarding should currently happen. The tap outlives a mid-air
    /// drag so the mirrored app is guaranteed to receive its mouse-up.
    var wantsActive = false { didSet { updateTapState() } }

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    private struct DragSession {
        let target: ForwardTarget
        var point: CGPoint     // current virtual location on the mirrored display
        var buttonsDown: Int
    }
    private var session: DragSession?

    deinit {
        if let source = runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
    }

    private func updateTapState() {
        if wantsActive {
            if tap == nil { createTap() }
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        } else if session == nil, let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
    }

    private func createTap() {
        guard Accessibility.trusted else { return }
        let types: [CGEventType] = [.leftMouseDown, .leftMouseUp, .leftMouseDragged,
                                    .rightMouseDown, .rightMouseUp, .rightMouseDragged,
                                    .otherMouseDown, .otherMouseUp, .otherMouseDragged,
                                    .scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        tap = CGEvent.tapCreate(tap: .cghidEventTap,
                                place: .headInsertEventTap,
                                options: .defaultTap,
                                eventsOfInterest: mask,
                                callback: mouseForwarderCallback,
                                userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else {
            NSLog("ScreenInScreen: could not create event tap — Accessibility access missing?")
            return
        }
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
    }

    func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // The system cut us off (slow main thread, secure input, …) —
            // recover instead of silently losing click-through forever.
            session = nil
            if wantsActive, let tap { CGEvent.tapEnable(tap: tap, enable: true) }

        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if session != nil {
                // A second button joined an ongoing gesture (e.g. right-click
                // while left-dragging) — keep it at the same virtual point.
                session!.buttonsDown += 1
                event.location = session!.point
            } else if wantsActive, let target = targetProvider(event.location) {
                let point = target.clamp(target.remotePoint(for: event.location))
                session = DragSession(target: target, point: point, buttonsDown: 1)
                event.location = point
            }

        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            if var s = session {
                // Integrate hardware deltas rather than trusting the event's
                // absolute location: once earlier events were relocated, the
                // absolute stream no longer describes the user's hand.
                let dx = CGFloat(event.getIntegerValueField(.mouseEventDeltaX))
                let dy = CGFloat(event.getIntegerValueField(.mouseEventDeltaY))
                s.point = s.target.clamp(CGPoint(x: s.point.x + dx * s.target.scale.x,
                                                 y: s.point.y + dy * s.target.scale.y))
                session = s
                event.location = s.point
            }

        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            if var s = session {
                event.location = s.point
                s.buttonsDown -= 1
                if s.buttonsDown <= 0 { endSession(s) } else { session = s }
            }

        case .scrollWheel:
            if let s = session {
                event.location = s.point
            } else if wantsActive, let target = targetProvider(event.location) {
                event.location = target.clamp(target.remotePoint(for: event.location))
            }

        default:
            break
        }
        return Unmanaged.passUnretained(event)
    }

    private func endSession(_ s: DragSession) {
        session = nil
        // Park the cursor back over the preview at the spot matching where the
        // gesture ended, so the pointer is never stranded on the other monitor.
        // Slightly delayed so the window server processes the mouse-up first.
        let home = s.target.localPoint(for: s.point)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            CGWarpMouseCursorPosition(home)
            // Cancels the brief post-warp suppression of hardware deltas.
            CGAssociateMouseAndMouseCursorPosition(1)
        }
        if !wantsActive { updateTapState() }
    }
}
