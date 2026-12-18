import Foundation

/// VoiceOver strings for the meeting list and recording controls.
nonisolated enum MeetingAccessibility {
    /// One spoken label per meeting row: title, date, duration, status.
    /// Empty parts are skipped so an untitled meeting does not start with a stray comma.
    static func rowLabel(title: String, date: String, duration: String, status: TranscriptionStatus, isQueued: Bool) -> String {
        [title, date, duration, statusText(status, isQueued: isQueued)]
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    static func statusText(_ status: TranscriptionStatus, isQueued: Bool) -> String {
        switch status {
        case .completed: return "Transcribed"
        case .inProgress: return "Transcribing"
        case .failed: return isQueued ? "Queued" : "Transcription failed"
        case .notStarted: return isQueued ? "Queued" : "Not transcribed"
        }
    }

    static func recordingButtonValue(phase: RecordingPhase, elapsed: String) -> String {
        switch phase {
        case .idle: return "Ready"
        case .starting: return "Starting"
        case .recording: return "Recording, \(elapsed)"
        case .stopping: return "Finishing recording"
        }
    }
}
