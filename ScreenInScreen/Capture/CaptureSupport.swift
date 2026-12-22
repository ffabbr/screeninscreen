import Cocoa
import ScreenCaptureKit

extension CMSampleBuffer {
    /// ScreenCaptureKit also emits "idle"/"blank" frames when nothing
    /// changed — only `.complete` frames carry a new image worth showing.
    var isCompleteScreenFrame: Bool {
        guard isValid else { return false }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(self, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let raw = attachments.first?[.status] as? Int,
           SCFrameStatus(rawValue: raw) != .complete {
            return false
        }
        return true
    }
}

extension SCStreamConfiguration {
    /// The settings all our captures share: BGRA frames at up to 60 fps.
    /// Layers hold on to the surface they are showing, so a zero-copy stream
    /// needs a `queueDepth` with a few spare ones to keep rendering into.
    convenience init(width: Int, height: Int, queueDepth: Int, showsCursor: Bool) {
        self.init()
        self.width = width
        self.height = height
        self.queueDepth = queueDepth
        self.showsCursor = showsCursor
        pixelFormat = kCVPixelFormatType_32BGRA
        minimumFrameInterval = CMTime(value: 1, timescale: 60)
    }
}

extension CALayer {
    /// A layer for showing video frames. Sublayers animate implicitly — a
    /// 0.25 s crossfade per frame and rubber-banding on every resize would
    /// ruin the picture, so those animations are off.
    static func forFrames(gravity: CALayerContentsGravity = .resize) -> CALayer {
        let layer = CALayer()
        layer.contentsGravity = gravity
        layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
        return layer
    }
}
