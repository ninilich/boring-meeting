import Foundation

/// Pure watch for a microphone that delivers only exact digital zeros (hardware mute, HFP glitch).
/// Time is injected (seconds on any monotonic clock). It never stops a recording: after `threshold` seconds of
/// all-zero buffers it asks for ONE re-attach per zero episode. Any buffer with a non-zero sample ends the episode.
nonisolated struct ZeroWatch: Equatable {
    enum Action: Equatable {
        case none, requestReattach
    }

    /// Seconds of continuous all-zero buffers before one re-attach is requested.
    static let threshold: TimeInterval = 30

    private var episodeStart: TimeInterval?
    private var fired = false

    init() {}

    /// Feeds one buffer. Returns `.requestReattach` once per zero episode, when the threshold is reached.
    /// Non-finite or negative times are ignored.
    mutating func ingest(allZero: Bool, at time: TimeInterval) -> Action {
        guard time.isFinite, time >= 0 else { return .none }
        guard allZero else {
            episodeStart = nil
            fired = false
            return .none
        }
        guard let start = episodeStart else {
            episodeStart = time
            return .none
        }
        guard !fired, time - start >= Self.threshold else { return .none }
        fired = true
        return .requestReattach
    }

    mutating func reset() {
        episodeStart = nil
        fired = false
    }

    /// True when every sample is exactly zero (an empty buffer is not a zero buffer). No allocation.
    static func isAllZero(_ samples: UnsafeBufferPointer<Float>) -> Bool {
        guard !samples.isEmpty else { return false }
        for sample in samples where sample != 0 { return false }
        return true
    }
}
