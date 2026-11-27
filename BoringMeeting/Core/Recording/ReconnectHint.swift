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
}
