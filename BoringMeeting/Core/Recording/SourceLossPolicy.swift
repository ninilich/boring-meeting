import Foundation

nonisolated enum CaptureSource: Hashable, Comparable {
    case microphone, systemAudio
}

/// Sources that went away and the moment (seconds since the recording started) the first one did.
nonisolated struct SourceLoss: Equatable {
    /// Sources that were ever attached and are gone. A single source when only one was ever attached (e.g. system-only start).
    let sources: Set<CaptureSource>
    /// For the all-lost stop: the moment the last source went away (not the stop moment, which is the grace period later).
    let atElapsed: TimeInterval

    /// Two losses that reached the manager close together: one stop names all sources, at the earlier moment.
    func merged(with other: SourceLoss) -> SourceLoss {
        SourceLoss(sources: sources.union(other.sources), atElapsed: min(atElapsed, other.atElapsed))
    }
}

nonisolated enum CaptureIssue: Equatable {
    case sourcesLost(SourceLoss)
    case writeError(String)
    case willSleep(atElapsed: TimeInterval)
}

nonisolated enum StopReason: Equatable {
    case writeError
    case sourcesLost(SourceLoss)
    case systemSleep(atElapsed: TimeInterval)
}

/// There is no "continue" outcome and no restart action: whatever reaches the policy as an issue stops the recording.
/// The manager only reports a write error, sleep (by the owner) and the all-lost stop (no source left for the grace
/// period); losing one source is not reported.
nonisolated enum LossDecision: Equatable {
    case ignore
    case stop(StopReason)
}

/// Pure rules about lost or stale capture sources and the wording of a forced stop.
nonisolated enum SourceLossPolicy {
    static let writeErrorMessage = "Recording was stopped because audio could not be written to disk. Your storage may be full or the file system is unavailable."

    /// phase != .recording -> ignore; writeError -> stop(.writeError); willSleep -> stop(.systemSleep);
    /// sourcesLost: restricted to `captured`, empty -> ignore, otherwise stop(.sourcesLost).
    /// Fatal are only a write error, sleep and the all-lost stop; one lost source never reaches this function.
    static func decide(issue: CaptureIssue, phase: RecordingPhase, captured: Set<CaptureSource>) -> LossDecision {
        guard phase == .recording else { return .ignore }
        switch issue {
        case .writeError:
            return .stop(.writeError)
        case .willSleep(let atElapsed):
            return .stop(.systemSleep(atElapsed: atElapsed))
        case .sourcesLost(let loss):
            let restricted = loss.sources.intersection(captured)
            guard !restricted.isEmpty else { return .ignore }
            return .stop(.sourcesLost(SourceLoss(sources: restricted, atElapsed: loss.atElapsed)))
        }
    }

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

    static let savedSentence = "What was recorded is saved. Start a new recording to continue."
    static let notSavedSentence = "The recording could not be saved completely, check the recordings folder."

    /// "Recording stopped: the microphone was lost at 12:34. What was recorded is saved. Start a new recording to continue."
    /// system: "...: system audio was lost at ..."; both: "...: the microphone and system audio were lost at ..."
    /// The both-sources wording is the normal one for the all-lost stop; the single-source wording applies when only
    /// one source was ever attached.
    /// `atElapsed` is the moment the source went away, not the stop moment.
    static func stopMessage(for loss: SourceLoss, saved: Bool) -> String {
        let what: String
        if loss.sources.contains(.microphone), loss.sources.contains(.systemAudio) {
            what = "the microphone and system audio were lost"
        } else if loss.sources.contains(.systemAudio) {
            what = "system audio was lost"
        } else {
            what = "the microphone was lost"
        }
        return "Recording stopped: \(what) at \(formatElapsed(loss.atElapsed)). \(saved ? savedSentence : notSavedSentence)"
    }

    /// Same wording as `stopMessage(for:)`, for a stop caused by system sleep.
    static func sleepStopMessage(atElapsed: TimeInterval, saved: Bool) -> String {
        "Recording stopped: the Mac went to sleep at \(formatElapsed(atElapsed)). \(saved ? savedSentence : notSavedSentence)"
    }

    /// The text shown for a stop reason (also the body of the local notification).
    /// `saved: false` (the stop pipeline could not save the recording) drops the "saved" claim.
    static func message(for reason: StopReason, saved: Bool) -> String {
        switch reason {
        case .writeError: return writeErrorMessage
        case .sourcesLost(let loss): return stopMessage(for: loss, saved: saved)
        case .systemSleep(let atElapsed): return sleepStopMessage(atElapsed: atElapsed, saved: saved)
        }
    }

    /// "m:ss" below one hour, else "h:mm:ss". Negative or non-finite values read as 0:00.
    static func formatElapsed(_ seconds: TimeInterval) -> String {
        let total = seconds.isFinite ? max(0, Int(seconds)) : 0
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }
}
