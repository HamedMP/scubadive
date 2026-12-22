import CoreAudio
import Foundation

// The AX API is unchanged, but the settings pane was renamed on Golden Gate.
enum ControlPermission {
    static func pane(_ version: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion) -> String {
        version.majorVersion == 27 && version.minorVersion < 3
            ? "Device Control and Data Access" : "Accessibility"
    }

    static var guidance: String { "Enable Scubadive in Privacy & Security → " + pane() + "." }
}

/// Device IDs are process-local and can be reused after a disconnect. Only
/// pass stable UIDs between the menu, host and bridge.
enum AudioDevices {
    static let scubadive = "dev.scubadive.mic"
    static let blackHole = "BlackHole2ch_UID"
    private static let virtual = [scubadive, blackHole]
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    struct Snapshot: Sendable {
        let inputUID: String?
        let outputUID: String?

        func apply(to environment: inout [String: String]) {
            environment["SCUBADIVE_PREVIOUS_INPUT"] = inputUID
            environment["SCUBADIVE_PREVIOUS_OUTPUT"] = outputUID
        }
    }

    private enum Direction {
        case input, output
        var selector: AudioObjectPropertySelector {
            self == .input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
        }
        var scope: AudioObjectPropertyScope {
            self == .input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        }
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func number(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                               _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var property = address(selector, scope)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var property = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &value) == noErr,
              let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func uid(_ id: AudioDeviceID) -> String? {
        string(id, kAudioDevicePropertyDeviceUID)
    }

    private static func current(_ direction: Direction) -> String? {
        guard let id = number(system, direction.selector), id != kAudioObjectUnknown else { return nil }
        return uid(id)
    }

    static var canPlayRecording: Bool {
        guard let output = current(.output) else { return false }
        return !virtual.contains(output)
    }

    static var currentOutput: String? { current(.output) }
    static var currentInput: String? { current(.input) }

    private struct Device {
        let id: AudioDeviceID
        let uid: String
        let transport: UInt32

        var physical: Bool {
            !virtual.contains(uid) && transport != kAudioDeviceTransportTypeVirtual
                && transport != kAudioDeviceTransportTypeAggregate
        }
    }

    private static func devices(_ direction: Direction) -> [Device] {
        var property = address(kAudioHardwarePropertyDevices)
        let stride = MemoryLayout<AudioDeviceID>.stride
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size) == noErr,
              size > 0, Int(size) % stride == 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / stride)
        let result = ids.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(system, &property, 0, nil, &size, $0.baseAddress!)
        }
        guard result == noErr else { return [] }
        return ids.prefix(Int(size) / stride).compactMap { id in
            guard number(id, kAudioDevicePropertyDeviceIsAlive) == 1,
                  number(id, kAudioDevicePropertyDeviceCanBeDefaultDevice, direction.scope) == 1,
                  let name = uid(id), let type = number(id, kAudioDevicePropertyTransportType) else { return nil }
            return Device(id: id, uid: name, transport: type)
        }
    }

    struct Input: Identifiable, Equatable {
        let id: String
        let name: String
    }

    // Only the local menu sees device names and UIDs.
    static var inputs: [Input] {
        devices(.input).compactMap { device in
            guard let name = string(device.id, kAudioObjectPropertyName) else { return nil }
            return Input(id: device.uid, name: name)
        }
    }

    static let liveBuiltInKey = "live.useBuiltInMic"
    static var useBuiltInMic: Bool { UserDefaults.standard.bool(forKey: liveBuiltInKey) }

    static var builtInInputID: AudioDeviceID? {
        devices(.input).first { $0.transport == kAudioDeviceTransportTypeBuiltIn && $0.physical }?.id
    }

    static var builtInUID: String? {
        devices(.input).first { $0.transport == kAudioDeviceTransportTypeBuiltIn && $0.physical }?.uid
    }

    static func changeInput(to name: String, ifSafe: () -> Bool) -> Bool {
        guard let previous = currentInput,
              let device = devices(.input).first(where: { $0.uid == name }),
              ifSafe() else { return false }
        return select(device, .input, replacing: previous)
    }

    private static func preferred(in available: [Device]) -> String? {
        virtual.first { name in available.contains { $0.uid == name } }
    }

    static var preferredUID: String? { preferred(in: devices(.input)) }

    static var configuredUID: String? {
        guard let name = ProcessInfo.processInfo.environment["SCUBADIVE_AUDIO_UID"] ?? preferredUID else { return nil }
        guard virtual.contains(name), devices(.input).contains(where: { $0.uid == name }) else { return nil }
        return name
    }

    static func snapshot() -> Snapshot {
        let env = ProcessInfo.processInfo.environment
        func remember(_ direction: Direction, _ fallback: String?) -> String? {
            let name = current(direction)
            let available = devices(direction)
            return available.first { $0.uid == name && $0.physical }?.uid ?? fallback
        }
        return Snapshot(inputUID: remember(.input, env["SCUBADIVE_PREVIOUS_INPUT"]),
                        outputUID: remember(.output, env["SCUBADIVE_PREVIOUS_OUTPUT"]))
    }

    private static func select(_ device: Device, _ direction: Direction, replacing expected: String) -> Bool {
        guard uid(device.id) == device.uid, current(direction) == expected else { return false }
        if device.uid == expected { return true }
        var property = address(direction.selector)
        var value = device.id
        let size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectSetPropertyData(system, &property, 0, nil, size, &value) == noErr else { return false }
        for _ in 0..<12 {
            Thread.sleep(forTimeInterval: 0.025)
            if current(direction) == device.uid { return true }
        }
        return false
    }

    static func activate(_ name: String, replacing previous: String) -> Bool {
        guard virtual.contains(name), let device = devices(.input).first(where: { $0.uid == name }) else {
            return false
        }
        return select(device, .input, replacing: previous)
    }

    private static func destination(_ previous: String?, among available: [Device]) -> Device? {
        available.first { $0.physical && $0.uid == previous }
            ?? available.first { $0.physical && $0.transport == kAudioDeviceTransportTypeBuiltIn }
    }

    /// The bridge supplies a fresh launcher check immediately before a real
    /// microphone could become active. Never replace a user's own selection.
    static func restore(_ previous: Snapshot, automaticInput: String? = nil, canExposeMicrophone: () -> Bool) -> Bool {
        func restoreDefault(_ direction: Direction, _ saved: String?) -> Bool {
            guard let name = current(direction) else { return false }
            guard virtual.contains(name) else { return true }
            if let automaticInput, automaticInput != name { return true }
            guard let target = destination(saved, among: devices(direction)) else { return false }
            if direction == .input && !canExposeMicrophone() { return false }
            return select(target, direction, replacing: name)
        }
        // A voice turn only changes the input. Repair a virtual output solely
        // when the user explicitly chooses Restore Mac audio.
        let output = automaticInput != nil || restoreDefault(.output, previous.outputUID)
        let input = restoreDefault(.input, previous.inputUID)
        return input && output
    }

    // Synthetic fixtures only. No Core Audio reads, writes or AX calls.
    static func selfTest() -> Bool {
        let builtIn = Device(id: 1, uid: "built-in", transport: kAudioDeviceTransportTypeBuiltIn)
        let headset = Device(id: 2, uid: "headset", transport: kAudioDeviceTransportTypeUSB)
        let driver = Device(id: 3, uid: scubadive, transport: kAudioDeviceTransportTypeVirtual)
        let legacy = Device(id: 4, uid: blackHole, transport: kAudioDeviceTransportTypeVirtual)
        let all = [legacy, builtIn, driver, headset]
        return ControlPermission.pane(.init(majorVersion: 27, minorVersion: 2, patchVersion: 1)) == "Device Control and Data Access"
            && ControlPermission.pane(.init(majorVersion: 27, minorVersion: 3, patchVersion: 0)) == "Accessibility"
            && ControlPermission.pane(.init(majorVersion: 26, minorVersion: 2, patchVersion: 0)) == "Accessibility"
            && preferred(in: all) == scubadive
            && preferred(in: [builtIn, legacy]) == blackHole
            && preferred(in: [headset]) == nil
            && destination(headset.uid, among: all)?.uid == headset.uid
            && destination("disconnected", among: all)?.uid == builtIn.uid
            && destination(legacy.uid, among: all)?.uid == builtIn.uid
            && destination(nil, among: [driver, legacy, headset]) == nil
    }
}
