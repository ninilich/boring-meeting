import Foundation

/// Wording and timing of the "Reconnecting audio..." hint shown while a source is being re-attached.
nonisolated enum ReconnectHint {
    static let defaultDelay: TimeInterval = 1.0

    /// Shown only when the recovery has lasted longer than `delay` (strict), so quick switches do not flash it.
    static func shouldShow(recoveringSince: TimeInterval?, now: TimeInterval,
                           delay: TimeInterval = ReconnectHint.defaultDelay) -> Bool {
        guard let recoveringSince, recoveringSince.isFinite, now.isFinite else { return false }
        return now - recoveringSince > delay
    }

    /// The full visibility decision: only while recording, only while recovering, and only after the delay.
    static func isVisible(recovering: Bool, since: TimeInterval?, now: TimeInterval,
                          delay: TimeInterval = ReconnectHint.defaultDelay, phaseIsRecording: Bool) -> Bool {
        guard phaseIsRecording, recovering else { return false }
        return shouldShow(recoveringSince: since, now: now, delay: delay)
    }

    static func caption(compact: Bool) -> String {
        compact ? "Reconnecting..." : "Reconnecting audio..."
    }

    /// What the hint shows. Priority: not recording -> nil; no source -> `.noSources`; a recovery longer than the
    /// delay -> `.reconnecting`; then the steady "one source missing" states (shown immediately).
    static func hint(recovering: Bool, recoveringSince: TimeInterval?, now: TimeInterval,
                     availability: SourceAvailability, phaseIsRecording: Bool) -> SourceHint? {
        guard phaseIsRecording else { return nil }
        if availability.attached.isEmpty { return .noSources }
        if isVisible(recovering: recovering, since: recoveringSince, now: now, phaseIsRecording: true) {
            return .reconnecting
        }
        if availability.state(.microphone) != .attached { return .noMicrophone }
        if availability.state(.systemAudio) != .attached { return .noSystemAudio }
        return nil
    }

    static func caption(_ hint: SourceHint, compact: Bool) -> String {
        switch hint {
        case .reconnecting: return caption(compact: compact)
        case .noMicrophone: return compact ? "No microphone" : "No microphone, recording system audio"
        case .noSystemAudio: return compact ? "No system audio" : "No system audio, recording microphone"
        case .noSources: return compact ? "No audio" : "No audio source, waiting..."
        }
    }
}

/// A short status shown next to the recording control while the recording is not fully healthy.
nonisolated enum SourceHint: Equatable {
    case reconnecting, noMicrophone, noSystemAudio, noSources
}
