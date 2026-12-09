import Foundation
import CoreAudio

/// Answers "is there a usable default input device right now?" without creating an `AVAudioEngine`.
/// A protocol so the manager can be tested with a fake.
nonisolated protocol InputDeviceProbe: Sendable {
    func hasDefaultInputDevice() -> Bool
}

/// CoreAudio implementation: the default input device exists and has at least one input channel.
nonisolated struct CoreAudioInputProbe: InputDeviceProbe {
    init() {}

    func hasDefaultInputDevice() -> Bool {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        guard status == noErr, deviceID != AudioObjectID(kAudioObjectUnknown) else { return false }
        return Self.inputChannelCount(of: deviceID) > 0
    }

    /// Sum of the channels of all input streams (0 when the device has no input or the query fails).
    static func inputChannelCount(of deviceID: AudioObjectID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }

        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, raw) == noErr else { return 0 }

        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}

/// One CoreAudio property the listener watches.
nonisolated struct WatchedProperty: Hashable, Sendable {
    let object: AudioObjectID
    let selector: AudioObjectPropertySelector
    let scope: AudioObjectPropertyScope

    var address: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
}

/// Pure description of what is watched, so it can be tested without hardware.
nonisolated enum DeviceChangeWatch {
    /// System-wide properties: default input, default output and the device list.
    static var systemProperties: [WatchedProperty] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        return [kAudioHardwarePropertyDefaultInputDevice,
                kAudioHardwarePropertyDefaultOutputDevice,
                kAudioHardwarePropertyDevices].map {
            WatchedProperty(object: system, selector: $0, scope: kAudioObjectPropertyScopeGlobal)
        }
    }

    /// Per-device properties. On a MacBook a jack headset is another data source of the built-in device (same
    /// device id), so only these properties change when it is plugged in. Unknown ids give nothing.
    static func deviceProperties(for device: AudioObjectID) -> [WatchedProperty] {
        guard device != AudioObjectID(kAudioObjectUnknown) else { return [] }
        let input = kAudioObjectPropertyScopeInput
        let output = kAudioObjectPropertyScopeOutput
        return [
            WatchedProperty(object: device, selector: kAudioDevicePropertyDataSource, scope: input),
            WatchedProperty(object: device, selector: kAudioDevicePropertyDataSource, scope: output),
            WatchedProperty(object: device, selector: kAudioDevicePropertyStreamConfiguration, scope: input),
            WatchedProperty(object: device, selector: kAudioDevicePropertyJackIsConnected, scope: input),
            WatchedProperty(object: device, selector: kAudioDevicePropertyJackIsConnected, scope: output)
        ]
    }

    /// The default input device only (the mode of the capturing microphone).
    static var basicProperties: [WatchedProperty] {
        [WatchedProperty(object: AudioObjectID(kAudioObjectSystemObject),
                         selector: kAudioHardwarePropertyDefaultInputDevice,
                         scope: kAudioObjectPropertyScopeGlobal)]
    }

    /// Every property to watch for the given default devices, without duplicates (input and output may be one device).
    /// Not extended: just the default input device.
    static func properties(inputDevice: AudioObjectID, outputDevice: AudioObjectID,
                           extended: Bool = true) -> [WatchedProperty] {
        guard extended else { return basicProperties }
        var result = systemProperties
        var seen = Set(result)
        for property in deviceProperties(for: inputDevice) + deviceProperties(for: outputDevice)
        where seen.insert(property).inserted {
            result.append(property)
        }
        return result
    }

    /// Four-character code of a selector for log lines ("dIn " and so on).
    static func fourCC(_ value: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((value >> UInt32($0)) & 0xFF) }
        let printable = bytes.allSatisfy { $0 >= 0x20 && $0 < 0x7F }
        return printable ? String(decoding: bytes, as: UTF8.self) : String(value)
    }
}

/// Listens for changes that can make a microphone usable: the default input and output device, the device list,
/// and for the current default devices their data source, input stream configuration and jack state.
/// (CoreAudio property listeners on the main queue.) Usable on its own, so it also works while no microphone is
/// capturing (the manager waits for a device with it).
/// `start()` is idempotent (never two blocks registered); `stop()` and `deinit` remove every registration.
@MainActor
final class DefaultInputListener {

    /// Called on the main actor for every watched change.
    var onChange: (@MainActor () -> Void)?

    private var listenerBlock: AudioObjectPropertyListenerBlock?
    private var registered: [WatchedProperty] = []
    private var watchedInput = AudioObjectID(kAudioObjectUnknown)
    private var watchedOutput = AudioObjectID(kAudioObjectUnknown)

    var isListening: Bool { listenerBlock != nil }

    /// false (default): only the default input device, as the capturing microphone needs.
    /// true: the extended watch list, for the manager waiting for an absent microphone.
    let watchesExtended: Bool

    init(watchesExtended: Bool = false) {
        self.watchesExtended = watchesExtended
    }

    deinit {
        if let block = listenerBlock {
            Self.remove(registered, block: block)
        }
    }

    nonisolated private static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioObjectID {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        return status == noErr ? deviceID : AudioObjectID(kAudioObjectUnknown)
    }

    nonisolated private static func remove(_ properties: [WatchedProperty], block: @escaping AudioObjectPropertyListenerBlock) {
        for property in properties {
            var address = property.address
            AudioObjectRemovePropertyListenerBlock(property.object, &address, .main, block)
        }
    }

    /// Registers the listener. A repeated call replaces the previous registration.
    func start() {
        stop()
        let block: AudioObjectPropertyListenerBlock = { [weak self] count, addresses in
            var names: [String] = []
            for index in 0..<Int(count) {
                names.append(DeviceChangeWatch.fourCC(addresses[index].mSelector))
            }
            Task { @MainActor in
                guard let self, self.isListening else { return }
                if self.watchesExtended {
                    print("🎧 Audio device event: \(names.joined(separator: ","))")
                }
                self.refreshDeviceRegistrations()
                self.onChange?()
            }
        }
        listenerBlock = block
        registered = []
        watchedInput = AudioObjectID(kAudioObjectUnknown)
        watchedOutput = AudioObjectID(kAudioObjectUnknown)
        refreshDeviceRegistrations(force: true)
        if registered.isEmpty {
            listenerBlock = nil
            print("⚠️ Could not listen for audio device changes")
        }
    }

    func stop() {
        guard let block = listenerBlock else { return }
        Self.remove(registered, block: block)
        registered = []
        listenerBlock = nil
        watchedInput = AudioObjectID(kAudioObjectUnknown)
        watchedOutput = AudioObjectID(kAudioObjectUnknown)
    }

    /// Moves the per-device listeners to the current default devices (remove from the old, add to the new).
    /// Properties a device does not support are skipped without a message.
    private func refreshDeviceRegistrations(force: Bool = false) {
        guard let block = listenerBlock else { return }
        let input = Self.defaultDevice(kAudioHardwarePropertyDefaultInputDevice)
        let output = Self.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
        guard force || input != watchedInput || output != watchedOutput else { return }

        let wanted = DeviceChangeWatch.properties(inputDevice: input, outputDevice: output,
                                                      extended: watchesExtended)
        let wantedSet = Set(wanted)
        let stale = registered.filter { !wantedSet.contains($0) }
        Self.remove(stale, block: block)
        var kept = registered.filter { wantedSet.contains($0) }
        let keptSet = Set(kept)
        for property in wanted where !keptSet.contains(property) {
            var address = property.address
            let status = AudioObjectAddPropertyListenerBlock(property.object, &address, .main, block)
            if status == noErr {
                kept.append(property)
            } else if property.object == AudioObjectID(kAudioObjectSystemObject) {
                print("⚠️ Could not listen for \(DeviceChangeWatch.fourCC(property.selector)) (\(status))")
            }
        }
        registered = kept
        watchedInput = input
        watchedOutput = output
    }
}
