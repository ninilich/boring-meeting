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

/// Listens for changes of the system default input device (CoreAudio property listener on the main queue).
/// Usable on its own, so it also works while no microphone is capturing (the manager waits for a device with it).
/// `start()` is idempotent (never two blocks registered); `stop()` and `deinit` remove the block.
@MainActor
final class DefaultInputListener {

    /// Called on the main actor for every change of the default input device.
    var onChange: (@MainActor () -> Void)?

    private var listenerBlock: AudioObjectPropertyListenerBlock?

    var isListening: Bool { listenerBlock != nil }

    init() {}

    deinit {
        if let block = listenerBlock {
            var address = Self.address
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
        }
    }

    nonisolated private static var address: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    /// Registers the listener. A repeated call replaces the previous registration.
    func start() {
        stop()
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                self?.onChange?()
            }
        }
        var address = Self.address
        let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
        if status == noErr {
            listenerBlock = block
        } else {
            print("⚠️ Could not listen for default input changes (\(status))")
        }
    }

    func stop() {
        guard let block = listenerBlock else { return }
        var address = Self.address
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
        listenerBlock = nil
    }
}
