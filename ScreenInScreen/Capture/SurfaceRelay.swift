import CoreMedia
import CoreVideo
import IOSurface

/// Hands the newest frame of a stream to the main thread as a bare IOSurface.
/// The surface goes straight into a layer's `contents` — no copy, no CPU
/// readback — and delivery is coalesced so a busy main thread only ever
/// sees the newest frame.
final class SurfaceRelay {
    private let lock = NSLock()
    private var pending: IOSurface?
    private var scheduled = false
    private let deliver: (IOSurface) -> Void

    /// `deliver` runs on the main thread.
    init(deliver: @escaping (IOSurface) -> Void) { self.deliver = deliver }

    /// Call from the stream's sample-handler queue.
    func handle(_ sb: CMSampleBuffer) {
        guard sb.isCompleteScreenFrame,
              let buffer = sb.imageBuffer,
              let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue()
        else { return }

        lock.lock()
        pending = surface
        let needsSchedule = !scheduled
        scheduled = true
        lock.unlock()
        guard needsSchedule else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let next = self.pending
            self.pending = nil
            self.scheduled = false
            self.lock.unlock()
            if let next { self.deliver(next) }
        }
    }

    func clear() {
        lock.lock()
        pending = nil
        lock.unlock()
    }
}
