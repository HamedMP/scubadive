import AVFoundation
@preconcurrency import WebRTC

// Optional, per-peer WebRTC audio device. AUHAL binds the input unit only.
// The output unit follows the Mac's speakers. Neither changes system defaults.
final class LiveBuiltInAudio: NSObject, RTCAudioDevice {
    private var delegate: RTCAudioDeviceDelegate?
    private var capture: Unit?
    private var playback: Unit?
    private var allowed = false
    private(set) var isRecording = false
    var isPlaying: Bool { playback != nil }
    var isInitialized: Bool { delegate != nil }
    var isPlayoutInitialized: Bool { isInitialized }
    var isRecordingInitialized: Bool { isInitialized }
    let inputNumberOfChannels = 1, outputNumberOfChannels = 1
    let deviceOutputSampleRate = 48_000.0
    private(set) var deviceInputSampleRate = 48_000.0
    let inputIOBufferDuration = 0.01, outputIOBufferDuration = 0.01
    let inputLatency = 0.0, outputLatency = 0.0

    func initialize(with delegate: RTCAudioDeviceDelegate) -> Bool {
        self.delegate = delegate
        return true
    }

    func terminateDevice() -> Bool {
        _ = stopRecording()
        _ = stopPlayout()
        allowed = false
        delegate = nil
        return true
    }

    func initializePlayout() -> Bool { isInitialized }
    func initializeRecording() -> Bool { isInitialized }

    func startPlayout() -> Bool {
        guard let delegate else { return false }
        if playback == nil { playback = Unit(delegate: delegate, input: nil, rate: deviceOutputSampleRate) }
        return isPlaying
    }

    func stopPlayout() -> Bool {
        playback?.stop()
        playback = nil
        delegate?.notifyAudioOutputInterrupted()
        return true
    }

    // WebRTC can request recording before a local track is attached. Only
    // start hardware when Live has authorized a voice track after video startup.
    func startRecording() -> Bool {
        isRecording = true
        return !allowed || openInput()
    }

    func stopRecording() -> Bool {
        isRecording = false
        closeInput()
        return true
    }

    @discardableResult
    func permitInput(_ value: Bool) -> Bool {
        guard let delegate else { return !value }
        var result = true
        delegate.dispatchSync {
            self.allowed = value
            if value {
                result = self.isRecording && self.openInput()
            } else {
                self.closeInput()
            }
        }
        return result
    }

    private func closeInput() {
        guard capture != nil else { return }
        capture?.stop()
        capture = nil
        delegate?.notifyAudioInputInterrupted()
    }

    private func openInput() -> Bool {
        if capture != nil { return true }
        guard let delegate, let id = AudioDevices.builtInInputID,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return false }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var rate = 0.0
        var size = UInt32(MemoryLayout.size(ofValue: rate))
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &rate) == noErr,
              rate >= 8_000, rate <= 96_000 else { return false }
        deviceInputSampleRate = rate
        delegate.notifyAudioInputParametersChange()
        capture = Unit(delegate: delegate, input: id, rate: rate)
        return capture != nil
    }

    private final class Unit {
        let audio: AudioUnit
        let deliver: RTCAudioDeviceDeliverRecordedDataBlock
        let render: RTCAudioDeviceGetPlayoutDataBlock

        init?(delegate: RTCAudioDeviceDelegate, input: AudioDeviceID?, rate: Double) {
            var spec = AudioComponentDescription(componentType: kAudioUnitType_Output,
                componentSubType: input == nil ? kAudioUnitSubType_DefaultOutput : kAudioUnitSubType_HALOutput,
                componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
            var instance: AudioUnit?
            guard let component = AudioComponentFindNext(nil, &spec),
                  AudioComponentInstanceNew(component, &instance) == noErr, let instance else { return nil }
            audio = instance
            deliver = delegate.deliverRecordedData
            render = delegate.getPlayoutData
            func set<T>(_ key: AudioUnitPropertyID, _ scope: AudioUnitScope, _ bus: UInt32, _ value: T) -> Bool {
                withUnsafeBytes(of: value) {
                    AudioUnitSetProperty(instance, key, scope, bus, $0.baseAddress, UInt32($0.count)) == noErr
                }
            }
            guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate,
                                             channels: 1, interleaved: true) else { return nil }
            let callback = AURenderCallbackStruct(inputProc: { context, flags, time, bus, frames, buffers in
                let unit = Unmanaged<Unit>.fromOpaque(context).takeUnretainedValue()
                if let buffers, bus == 0 {
                    return unit.render(flags, time, Int(bus), frames, buffers)
                }
                return unit.deliver(flags, time, 1, frames, nil, UnsafeMutableRawPointer(unit.audio)) { flags, time, bus, frames, data, context in
                    AudioUnitRender(context!.assumingMemoryBound(to: AudioUnit.Pointee.self), flags, time, UInt32(bus), frames, data)
                }
            }, inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
            if let input {
                guard set(kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, UInt32(1)),
                      set(kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, UInt32(0)),
                      set(kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, input),
                      set(kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, format.streamDescription.pointee),
                      set(kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, callback),
                      AudioDevices.builtInInputID == input else { return nil }
            } else {
                guard set(kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, format.streamDescription.pointee),
                      set(kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, callback) else { return nil }
            }
            guard AudioUnitInitialize(instance) == noErr, AudioOutputUnitStart(instance) == noErr else { return nil }
        }

        func stop() { AudioOutputUnitStop(audio) }

        deinit {
            AudioOutputUnitStop(audio)
            AudioUnitUninitialize(audio)
            AudioComponentInstanceDispose(audio)
        }
    }
}
