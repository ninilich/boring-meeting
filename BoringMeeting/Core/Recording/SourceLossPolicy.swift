import Foundation

nonisolated enum CaptureSource: Hashable, Comparable {
    case microphone, systemAudio
}

/// Pure rules about lost or stale capture sources. The stop decision and the stop messages are added in a later stage.
nonisolated enum SourceLossPolicy {
    /// Sources whose last buffer is older than `timeout` (strict >). A source that is recovering is skipped.
    /// Used only to START a re-attach, never to stop directly.
    static func staleSources(now: Date, lastMic: Date?, lastSystem: Date?, monitorSystem: Bool,
                             micRecovering: Bool, systemRecovering: Bool, timeout: TimeInterval) -> Set<CaptureSource> {
        var stale: Set<CaptureSource> = []
        if !micRecovering, let lastMic, now.timeIntervalSince(lastMic) > timeout {
            stale.insert(.microphone)
        }
        if monitorSystem, !systemRecovering, let lastSystem, now.timeIntervalSince(lastSystem) > timeout {
            stale.insert(.systemAudio)
        }
        return stale
    }
}
