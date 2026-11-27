import Foundation

/// Rate and channel count of an audio stream (pure value, no AVFoundation).
nonisolated struct AudioFormatSpec: Equatable {
    let sampleRate: Double
    let channels: UInt32
}

/// How the writer must treat an incoming microphone buffer.
nonisolated enum MicWritePath: Equatable {
    /// Same rate and channels as the file: write the buffer as is.
    case direct
    /// Different rate and/or channels: convert on the writer queue. `channelMap` has one entry per file channel.
    case convert(channelMap: [Int])
    /// Format that cannot be recorded (rate out of range or no channels).
    case reject
}

/// Pure planning for the fixed mic file format. The file keeps the format it was created with;
/// buffers in any other format are converted instead of aborting the recording.
nonisolated enum MicFormatPlan {
    static let maxFileChannels: UInt32 = 2
    static let supportedRates: ClosedRange<Double> = 8_000...192_000

    /// File format chosen at start: same rate, channels clamped to 1...2. Nil if rate or channels are invalid.
    static func fileSpec(forStart input: AudioFormatSpec) -> AudioFormatSpec? {
        guard input.sampleRate.isFinite,
              supportedRates.contains(input.sampleRate),
              input.channels > 0 else { return nil }
        return AudioFormatSpec(sampleRate: input.sampleRate, channels: min(input.channels, maxFileChannels))
    }

    /// `direct` only when rate and channels are equal; `reject` for unusable incoming formats.
    static func decide(file: AudioFormatSpec, incoming: AudioFormatSpec) -> MicWritePath {
        guard incoming.sampleRate.isFinite,
              supportedRates.contains(incoming.sampleRate),
              incoming.channels > 0 else { return .reject }
        if incoming.sampleRate == file.sampleRate && incoming.channels == file.channels {
            return .direct
        }
        return .convert(channelMap: channelMap(from: incoming.channels, to: file.channels))
    }

    /// N->1: [0]; 1->2: [0,0]; N>=2 -> 2: [0,1]. One entry per output channel.
    static func channelMap(from inChannels: UInt32, to outChannels: UInt32) -> [Int] {
        guard inChannels > 0, outChannels > 0 else { return [] }
        return (0..<Int(outChannels)).map { index in
            index < Int(inChannels) ? index : 0
        }
    }

    /// ceil(frames * outRate / inRate) + 1024 slack. Never 0.
    static func outputCapacity(inputFrames: UInt32, inRate: Double, outRate: Double) -> UInt32 {
        let slack: Double = 1024
        guard inRate > 0, outRate > 0, inRate.isFinite, outRate.isFinite else {
            return inputFrames &+ UInt32(slack)
        }
        let scaled = (Double(inputFrames) * outRate / inRate).rounded(.up) + slack
        return UInt32(min(scaled, Double(UInt32.max)))
    }
}
