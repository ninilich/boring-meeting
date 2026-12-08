import Foundation

/// Pure decisions of the start sequence and of the loss bookkeeping of `AudioCaptureManager`.
nonisolated enum StartSequence {
    /// Result of the microphone start. `probe` is whether a default input device exists; `startError` is the error
    /// `start()` threw (nil when it succeeded or was not attempted because the probe said no device).
    /// No device or `noMicrophoneFound` -> absent; any other error -> failed; no error -> started.
    static func micResult(probe: Bool, startError: Error?) -> SourceStartResult {
        guard probe else { return .absent }
        guard let startError else { return .started }
        if let error = startError as? AudioCaptureError, case .noMicrophoneFound = error { return .absent }
        return .failed
    }
}

nonisolated enum SystemStartGate {
    /// A system stream that started without a usable format cannot be the only source: it counts as failed.
    /// Applies only when the microphone is absent; otherwise the system result is returned unchanged.
    static func demote(mic: SourceStartResult, system: SourceStartResult, hasFormat: Bool) -> SourceStartResult {
        if mic == .absent, system == .started, !hasFormat { return .failed }
        return system
    }
}

nonisolated enum LossBookkeeping {
    /// Policy time of a source loss. A source that attached late and never delivered a buffer since
    /// (`recordPolicyTime` is the time of that attach) counts as a failed try at the attach time; otherwise `now`.
    static func policyTime(delivered: Bool, recordPolicyTime: TimeInterval?, now: TimeInterval) -> TimeInterval {
        if let recordPolicyTime, !delivered { return recordPolicyTime }
        return now
    }
}

nonisolated enum AllLostReport {
    /// The report for the all-lost stop, or nil while `AllLostPolicy` says keep waiting.
    /// Sources are the ones ever attached (both when none, which cannot happen after a successful start);
    /// `atElapsed` is the moment the last source went away.
    static func make(availability: SourceAvailability, everAttached: Set<CaptureSource>,
                     nowElapsed: TimeInterval) -> SourceLoss? {
        guard case .stop(let atElapsed) = AllLostPolicy.decide(availability, nowElapsed: nowElapsed) else { return nil }
        let sources: Set<CaptureSource> = everAttached.isEmpty ? [.microphone, .systemAudio] : everAttached
        return SourceLoss(sources: sources, atElapsed: atElapsed)
    }
}

nonisolated enum DeviceEventThrottle {
    /// A device event starts a try only when the last device-event try (`lastTry`, nil = none yet) is at least
    /// `minInterval` seconds ago.
    static func shouldTry(now: TimeInterval, lastTry: TimeInterval?, minInterval: TimeInterval) -> Bool {
        guard let lastTry else { return true }
        return now - lastTry >= minInterval
    }
}

nonisolated enum SavedDuration {
    /// Duration stored with the meeting. For the all-lost forced stop it is the moment the last source went away
    /// (clamped to 0...wallClock): the grace period after that holds no audio. Other stops use the wall clock.
    static func forStop(reason: StopReason?, wallClock: TimeInterval) -> TimeInterval {
        if case .sourcesLost(let loss)? = reason {
            return min(max(0, loss.atElapsed), wallClock)
        }
        return wallClock
    }
}
