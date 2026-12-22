import CoreImage
import CoreMedia
import QuartzCore

/// Renders SCStream sample buffers off the main thread and hands the newest
/// frame to a CALayer, coalescing so a slow main thread can never accumulate
/// an unbounded backlog of stale frames.
final class FrameRelay {
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private let lock = NSLock()
    private var pending: CGImage?
    private var scheduled = false
    private weak var layer: CALayer?
    /// While paused the layer keeps its current picture, but frames are
    /// still rendered: `latest` is shown the moment the pause ends, even if
    /// nothing on screen changes (an idle screen produces no new frames).
    private var paused = false
    private var latest: CGImage?

    /// Device-pixel size to Lanczos-resample frames to (nil: use as captured).
    /// Guarded by `lock`: written from the main thread, read per frame.
    private var targetSize: CGSize?
    private let lanczos = CIFilter(name: "CILanczosScaleTransform")

    init(layer: CALayer) { self.layer = layer }

    /// Resample every frame to exactly this pixel size before display.
    /// Lanczos keeps downscaled text markedly crisper than the capture
    /// pipeline's own scaler — capture at native resolution and let this
    /// do the single, high-quality scale to the output's pixel grid.
    func setTargetPixelSize(_ size: CGSize?) {
        lock.lock()
        targetSize = size
        lock.unlock()
    }

    /// Call from the stream's sample-handler queue.
    func handle(_ sb: CMSampleBuffer) {
        guard sb.isCompleteScreenFrame, let buf = sb.imageBuffer else { return }

        var ciImg = CIImage(cvImageBuffer: buf)

        lock.lock()
        let target = targetSize
        lock.unlock()
        if let target, target.width > 1, target.height > 1, ciImg.extent.height > 1,
           abs(target.width - ciImg.extent.width) > 0.5 || abs(target.height - ciImg.extent.height) > 0.5,
           let filter = lanczos {
            let scale = target.height / ciImg.extent.height
            filter.setValue(ciImg, forKey: kCIInputImageKey)
            filter.setValue(scale, forKey: kCIInputScaleKey)
            filter.setValue((target.width / ciImg.extent.width) / scale, forKey: kCIInputAspectRatioKey)
            if let scaled = filter.outputImage {
                ciImg = scaled.cropped(to: CGRect(x: 0, y: 0,
                                                  width: target.width.rounded(),
                                                  height: target.height.rounded()))
            }
        }

        guard let cgImg = ciContext.createCGImage(ciImg, from: ciImg.extent) else { return }

        lock.lock()
        pending = cgImg
        latest = cgImg
        let needsSchedule = !scheduled
        scheduled = true
        lock.unlock()

        guard needsSchedule else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let img = self.pending
            self.pending = nil
            self.scheduled = false
            let isPaused = self.paused
            self.lock.unlock()
            if !isPaused, let img { self.layer?.contents = img }
        }
    }

    /// Hold the layer on its current picture (true) or resume live frames
    /// (false), jumping straight to the newest one. Main thread.
    func setPaused(_ pause: Bool) {
        lock.lock()
        paused = pause
        let img = latest
        lock.unlock()
        if !pause, let img { layer?.contents = img }
    }

    /// Forget every frame rendered so far: resuming then keeps the held
    /// picture until a newer frame arrives. For frames that may still show
    /// something the capture filter has just been told to leave out.
    func clear() {
        lock.lock()
        pending = nil
        latest = nil
        lock.unlock()
    }
}
