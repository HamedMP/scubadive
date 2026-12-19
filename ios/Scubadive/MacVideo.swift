import UIKit
import CoreImage
@preconcurrency import WebRTC

/// Bridge the authenticated Mac display feed into Live's H.264 sender.
/// Only one frame is converted at a time. This source never opens a camera.
@MainActor final class MacVideo {
    private let sender: RTCRtpSender
    private let source: RTCVideoSource
    private let capturer: RTCVideoCapturer
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let track: RTCVideoTrack

    init(sender: RTCRtpSender) {
        self.sender = sender
        let video = WebLink.factory.videoSource()
        source = video
        capturer = RTCVideoCapturer(delegate: video)
        track = WebLink.factory.videoTrack(with: video, trackId: "mac-display")
        sender.track = track
    }

    func push(_ jpeg: Data) -> UIImage? {
        guard track.isEnabled, jpeg.count <= 2 * 1024 * 1024,
              let image = UIImage(data: jpeg), let cg = image.cgImage,
              (2...1920).contains(cg.width), (2...1920).contains(cg.height) else { return nil }
        var pixels: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:] as NSDictionary] as CFDictionary
        // H.264 encoders expect even dimensions for 4:2:0 video.
        guard CVPixelBufferCreate(nil, cg.width & ~1, cg.height & ~1,
                                  kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                  attrs, &pixels) == kCVReturnSuccess, let pixels else { return nil }
        context.render(CIImage(cgImage: cg), to: pixels)
        let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: pixels), rotation: ._0,
                                  timeStampNs: Int64(DispatchTime.now().uptimeNanoseconds))
        source.capturer(capturer, didCapture: frame)
        return image
    }

    func setSharing(_ enabled: Bool) -> Bool {
        track.isEnabled = enabled
        sender.track = enabled ? track : nil
        return enabled ? sender.track?.trackId == track.trackId : sender.track == nil
    }

    func stop() {
        track.isEnabled = false
        sender.track = nil
    }
}
