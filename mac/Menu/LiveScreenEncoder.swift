import VideoToolbox
@preconcurrency import WebRTC

final class LiveScreenEncoderFactory: RTCDefaultVideoEncoderFactory {
    private let lock = NSLock()
    private weak var active: LiveScreenEncoder?
    var route: String { lock.withLock { active }?.route ?? "default" }

    override func createEncoder(_ info: RTCVideoCodecInfo) -> RTCVideoEncoder? {
        guard info.name.caseInsensitiveCompare("H264") == .orderedSame,
              info.parameters["packetization-mode"] == "1",
              let identifier = ScreenCompression.softwareID else { return super.createEncoder(info) }
        let encoder = LiveScreenEncoder(softwareID: identifier)
        lock.withLock { active = encoder }
        return encoder
    }
}

// VideoToolbox can accept frames without completing them while another app
// records. Never queue the fallback or the WebRTC stop behind a stuck driver.
final class LiveScreenEncoder: NSObject, RTCVideoEncoder {
    private let state = DispatchQueue(label: "dev.scubadive.live.encoder")
    private let softwareID: String
    private let makeHardware: () -> ScreenCompression
    private var current: ScreenCompression?
    private var callback: RTCVideoEncoderCallback?
    private var settings: RTCVideoEncoderSettings?
    private var bitrate: UInt32 = 0
    private var pending: RTCVideoFrame?
    private var timer: DispatchWorkItem?
    private var failed = false
    private var selected = "pending"
    var route: String { state.sync { selected } }

    init(softwareID: String, makeHardware: @escaping () -> ScreenCompression = { ScreenCompression() }) {
        self.softwareID = softwareID
        self.makeHardware = makeHardware
    }

    let resolutionAlignment = 2
    let applyAlignmentToAllSimulcastLayers = false
    let supportsNativeHandle = false
    func implementationName() -> String { "Scubadive H264" }
    func scalingSettings() -> RTCVideoEncoderQpThresholds? { nil }
    func setCallback(_ callback: RTCVideoEncoderCallback?) { state.sync { self.callback = callback } }

    func startEncode(with settings: RTCVideoEncoderSettings, numberOfCores: Int32) -> Int {
        state.sync {
            stop()
            self.settings = settings
            bitrate = settings.startBitrate
            failed = false
            start(makeHardware(), route: "hardware")
        }
        return 0
    }

    private func start(_ encoder: ScreenCompression, route: String) {
        guard let settings else { return }
        current = encoder
        selected = route
        encoder.queue.async { [weak self, bitrate] in
            if !encoder.start(settings, bitrate: bitrate) {
                self?.failure(encoder, reason: "unavailable")
            }
        }
    }

    private func stop() {
        timer?.cancel()
        timer = nil
        pending = nil
        if let current { current.queue.async { current.close() } }
        current = nil
        selected = "pending"
    }

    func release() -> Int {
        state.sync {
            stop()
            settings = nil
        }
        return 0
    }

    func setBitrate(_ bitrateKbit: UInt32, framerate: UInt32) -> Int32 {
        state.sync {
            guard let current, !failed else { return -1 }
            bitrate = bitrateKbit
            current.queue.async { [weak self] in
                if !current.setBitrate(bitrateKbit) { self?.failure(current, reason: "bitrate") }
            }
            return 0
        }
    }

    func encode(_ frame: RTCVideoFrame, codecSpecificInfo: RTCCodecSpecificInfo?, frameTypes: [NSNumber]) -> Int {
        // The driver can block inside EncodeFrame. Keep queued work from
        // pinning ScreenCaptureKit's finite pool while it is blocked.
        let owned: RTCVideoFrame
        if frame.buffer is RTCCVPixelBuffer {
            owned = RTCVideoFrame(buffer: frame.buffer.toI420(), rotation: frame.rotation, timeStampNs: frame.timeStampNs)
            owned.timeStamp = frame.timeStamp
        } else {
            owned = frame
        }
        return state.sync {
            guard let current, !failed, callback != nil else { return -1 }
            let key = frameTypes.contains { $0.uintValue == RTCFrameType.videoFrameKey.rawValue }
            submit(owned, to: current, key: key)
            return 0
        }
    }

    private func submit(_ frame: RTCVideoFrame, to encoder: ScreenCompression, key: Bool) {
        if encoder.hardware {
            pending = frame
            if timer == nil { watch(encoder) }
        }
        let stamp = frame.timeStampNs
        encoder.queue.async { [weak self, encoder] in
            guard let self, self.state.sync(execute: { encoder === self.current }) else { return }
            encoder.encode(frame, key: key) { [weak self, weak encoder] image in
                guard let self, let encoder else { return }
                self.state.async {
                    guard encoder === self.current else { return }
                    guard let image else { self.recover(encoder, reason: "encode"); return }
                    self.timer?.cancel()
                    self.timer = nil
                    if self.pending?.timeStampNs == stamp {
                        self.pending = nil
                    } else if self.pending != nil { self.watch(encoder) }
                    let info = RTCCodecSpecificInfoH264()
                    info.packetizationMode = .nonInterleaved
                    _ = self.callback?(image, info)
                }
            }
        }
    }

    // Only arm the deadline while waiting on submitted work. Each successful
    // output buys another interval if newer work is still outstanding.
    private func watch(_ encoder: ScreenCompression) {
        let work = DispatchWorkItem { [weak self, weak encoder] in
            guard let self, let encoder else { return }
            self.recover(encoder, reason: "stall")
        }
        timer = work
        state.asyncAfter(deadline: .now() + .milliseconds(650), execute: work)
    }

    private func failure(_ encoder: ScreenCompression, reason: String) {
        state.async { self.recover(encoder, reason: reason) }
    }

    private func recover(_ encoder: ScreenCompression, reason: String) {
        guard current === encoder else { return }
        guard encoder.hardware else { failed = true; return }
        let frame = pending
        stop()
        let software = ScreenCompression(identifier: softwareID)
        start(software, route: "software reason=\(reason)")
        // A static desktop may not supply another frame. Only retry the
        // latest outstanding one, with fresh parameter sets and an IDR.
        if let frame { submit(frame, to: software, key: true) }
    }
}

class ScreenCompression {
    let queue = DispatchQueue(label: "dev.scubadive.live.compression", qos: .userInitiated)
    private let identifier: String?
    var hardware: Bool { identifier == nil }
    init(identifier: String? = nil) { self.identifier = identifier }
    static let softwareID: String? = {
        var list: CFArray?
        guard VTCopyVideoEncoderList(nil, &list) == noErr, let encoders = list as? [[CFString: Any]] else { return nil }
        return encoders.first {
            ($0[kVTVideoEncoderList_CodecType] as? UInt32) == kCMVideoCodecType_H264 &&
            ($0[kVTVideoEncoderList_IsHardwareAccelerated] as? Bool) != true
        }?[kVTVideoEncoderList_EncoderID] as? String
    }()

    private var session: VTCompressionSession?

    func start(_ settings: RTCVideoEncoderSettings, bitrate: UInt32) -> Bool {
        let specification: [CFString: Any]
        if let identifier {
            specification = [kVTVideoEncoderSpecification_EncoderID: identifier,
                             kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: false]
        } else {
            specification = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true]
        }
        let pixels = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8Planar] as CFDictionary
        guard VTCompressionSessionCreate(allocator: nil, width: Int32(settings.width), height: Int32(settings.height),
                codecType: kCMVideoCodecType_H264, encoderSpecification: specification as CFDictionary,
                imageBufferAttributes: pixels, compressedDataAllocator: nil, outputCallback: nil,
                refcon: nil, compressionSessionOut: &session) == noErr, let session else { return false }
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_Baseline_3_1,
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ExpectedFrameRate: 8,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: 40
        ]
        guard VTSessionSetProperties(session, propertyDictionary: properties as CFDictionary) == noErr,
              setBitrate(bitrate),
              VTCompressionSessionPrepareToEncodeFrames(session) == noErr else {
            close()
            return false
        }
        return true
    }

    func close() {
        if let session { VTCompressionSessionInvalidate(session) }
        session = nil
    }

    func setBitrate(_ bitrateKbit: UInt32) -> Bool {
        guard let session else { return false }
        return VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate,
                                    value: NSNumber(value: Int(max(1, bitrateKbit)) * 1000)) == noErr
    }

    func encode(_ frame: RTCVideoFrame, key: Bool, output: @escaping (RTCEncodedImage?) -> Void) {
        guard let session, let pool = VTCompressionSessionGetPixelBufferPool(session),
              let pixels = Self.copyPixels(frame.buffer.toI420(), pool: pool) else { output(nil); return }
        let options = key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let image = RTCEncodedImage()
        image.encodedWidth = frame.width
        image.encodedHeight = frame.height
        image.timeStamp = UInt32(bitPattern: frame.timeStamp)
        image.captureTimeMs = frame.timeStampNs / 1_000_000
        image.rotation = frame.rotation
        image.contentType = .screenshare
        let time = CMTime(value: frame.timeStampNs, timescale: 1_000_000_000)
        let status = VTCompressionSessionEncodeFrame(session, imageBuffer: pixels, presentationTimeStamp: time,
            duration: .invalid, frameProperties: options, infoFlagsOut: nil) { status, _, sample in
            guard status == noErr, let sample else { output(nil); return }
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
            let sync = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true
            guard let data = Self.annexB(sample, key: sync) else { output(nil); return }
            image.buffer = data
            image.frameType = sync ? .videoFrameKey : .videoFrameDelta
            output(image)
        }
        if status != noErr { output(nil) }
    }

    private static func copyPixels(_ source: RTCI420BufferProtocol, pool: CVPixelBufferPool) -> CVPixelBuffer? {
        var destination: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &destination) == kCVReturnSuccess, let destination,
              CVPixelBufferGetPlaneCount(destination) == 3,
              CVPixelBufferLockBaseAddress(destination, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(destination, []) }
        for (i, plane) in [(source.dataY, source.strideY), (source.dataU, source.strideU),
                           (source.dataV, source.strideV)].enumerated() {
            let width = Int(i == 0 ? source.width : source.chromaWidth)
            let height = Int(i == 0 ? source.height : source.chromaHeight)
            guard CVPixelBufferGetWidthOfPlane(destination, i) == width,
                  CVPixelBufferGetHeightOfPlane(destination, i) == height,
                  let dst = CVPixelBufferGetBaseAddressOfPlane(destination, i) else { return nil }
            let stride = CVPixelBufferGetBytesPerRowOfPlane(destination, i)
            for y in 0..<height {
                memcpy(dst.advanced(by: y * stride), plane.0.advanced(by: y * Int(plane.1)), width)
            }
        }
        return destination
    }

    // VideoToolbox produces AVCC. WebRTC expects start-code-delimited NAL
    // units, with the parameter sets repeated on every random access frame.
    private static func annexB(_ sample: CMSampleBuffer, key: Bool) -> Data? {
        guard let format = sample.formatDescription, let block = sample.dataBuffer else { return nil }
        var result = Data()
        let prefix: [UInt8] = [0, 0, 0, 1]
        var count = 0, length: Int32 = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: 0,
            parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &count,
            nalUnitHeaderLengthOut: &length) == noErr, length == 4 else { return nil }
        if key {
            for i in 0..<count {
                var bytes: UnsafePointer<UInt8>?
                var size = 0
                guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: i,
                    parameterSetPointerOut: &bytes, parameterSetSizeOut: &size, parameterSetCountOut: nil,
                    nalUnitHeaderLengthOut: nil) == noErr, let bytes else { return nil }
                result.append(contentsOf: prefix)
                result.append(bytes, count: size)
            }
        }
        var position = result.count
        let size = CMBlockBufferGetDataLength(block)
        guard size > 0 else { return nil }
        result.count += size
        let valid = result.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress, CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size,
                    destination: base.advanced(by: position)) == noErr else { return false }
            while raw.count - position >= 4 {
                let bytes = Int(UInt32(bigEndian: raw.loadUnaligned(fromByteOffset: position, as: UInt32.self)))
                guard bytes > 0, bytes <= raw.count - position - 4 else { return false }
                raw.storeBytes(of: UInt32(1).bigEndian, toByteOffset: position, as: UInt32.self)
                position += bytes + 4
            }
            return position == raw.count
        }
        return valid ? result : nil
    }
}
