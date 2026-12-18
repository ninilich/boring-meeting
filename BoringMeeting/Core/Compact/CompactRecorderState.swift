import Foundation

nonisolated enum CompactPrimaryAction: Equatable { case start, stop, none }

nonisolated enum CompactRecorderState: Equatable {
    case idle, starting, recording(elapsed: String), finishing, interrupted(message: String)

    /// `interruptedMessage` non-nil only while the "recording interrupted" flag is set.
    /// Starting, recording and stopping win over an interrupted message.
    init(phase: RecordingPhase, elapsed: TimeInterval, interruptedMessage: String?) {
        switch phase {
        case .starting: self = .starting
        case .recording: self = .recording(elapsed: Self.formatElapsed(elapsed))
        case .stopping: self = .finishing
        case .idle:
            if let interruptedMessage {
                self = .interrupted(message: interruptedMessage)
            } else {
                self = .idle
            }
        }
    }

    var primaryAction: CompactPrimaryAction {
        switch self {
        case .idle, .interrupted: return .start
        case .starting, .recording: return .stop
        case .finishing: return .none
        }
    }

    var isPrimaryEnabled: Bool { primaryAction != .none }

    var timerText: String {
        switch self {
        case .idle: return "0:00"
        case .recording(let elapsed): return elapsed
        case .starting, .finishing, .interrupted: return ""
        }
    }

    var statusCaption: String {
        switch self {
        case .idle: return "Ready"
        case .starting: return "Starting"
        case .recording: return ""
        case .finishing: return "Finishing"
        case .interrupted: return "Stopped"
        }
    }

    var showsLevel: Bool {
        if case .recording = self { return true }
        return false
    }

    var buttonAccessibilityLabel: String {
        switch self {
        case .idle, .interrupted: return "Start Recording"
        case .starting, .recording: return "Stop Recording"
        case .finishing: return "Finishing Recording"
        }
    }

    /// Same wording as `MeetingAccessibility.recordingButtonValue` (interrupted is idle + message: "Stopped").
    var accessibilityValue: String {
        switch self {
        case .idle: return "Ready"
        case .starting: return "Starting"
        case .recording(let elapsed): return "Recording, \(elapsed)"
        case .finishing: return "Finishing recording"
        case .interrupted: return "Stopped"
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .idle: return "BoringMeeting, Ready"
        case .starting: return "BoringMeeting, Starting"
        case .recording(let elapsed): return "BoringMeeting, Recording, \(elapsed)"
        case .finishing: return "BoringMeeting, Finishing"
        case .interrupted(let message):
            return message.isEmpty ? "BoringMeeting, Stopped" : "BoringMeeting, Stopped, \(message)"
        }
    }

    /// M:SS, or H:MM:SS from 3600 s. Fractions truncate; NaN, infinite and negative values give 0:00;
    /// finite values above 99 hours show 99:59:59.
    static func formatElapsed(_ elapsed: TimeInterval) -> String {
        guard elapsed.isFinite, elapsed > 0 else { return "0:00" }
        let total = Int(min(elapsed, RecordingTimeFormat.maxSeconds))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        if h > 0 { return String(format: "%ld:%02ld:%02ld", h, m, s) }
        return String(format: "%ld:%02ld", m, s)
    }
}
