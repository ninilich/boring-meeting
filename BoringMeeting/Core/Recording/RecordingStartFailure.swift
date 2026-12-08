import Foundation

/// Content of the alert shown when a recording cannot start.
nonisolated struct RecordingStartFailure: Equatable {
    enum SettingsPane: Equatable {
        case microphone, screenRecording

        var url: URL {
            switch self {
            case .microphone:
                return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
            case .screenRecording:
                return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
            }
        }
    }

    let title: String
    let message: String
    /// Non-nil: buttons "Open Settings" + "Cancel"; nil: single "OK".
    let pane: SettingsPane?

    static let micDenied = RecordingStartFailure(
        title: "Microphone access is off",
        message: "BoringMeeting cannot record because microphone access is turned off. Open System Settings, allow BoringMeeting under Privacy & Security > Microphone, then try again.",
        pane: .microphone
    )

    static let screenDenied = RecordingStartFailure(
        title: "Screen Recording access is off",
        message: "BoringMeeting needs Screen Recording permission to capture the audio of other participants. Open System Settings, allow BoringMeeting under Privacy & Security > Screen & System Audio Recording, then try again.",
        pane: .screenRecording
    )

    static let noMicrophone = RecordingStartFailure(
        title: "No microphone found",
        message: "Connect a microphone or choose an input device in System Settings > Sound, then try again.",
        pane: nil
    )

    static let noAudioSources = RecordingStartFailure(
        title: "No audio to record",
        message: "No microphone was found and system audio could not be captured. Connect a microphone or choose an input device in System Settings > Sound, then try again.",
        pane: nil
    )

    static let diskFull = RecordingStartFailure(
        title: "Not enough disk space",
        message: "There is not enough free space to start recording. Free up some space and try again.",
        pane: nil
    )

    static func fileCreation(detail: String) -> RecordingStartFailure {
        RecordingStartFailure(
            title: "Could not create the recording file",
            message: "Check that the disk has free space and try again." + detailsSuffix(detail),
            pane: nil
        )
    }

    static func generic(detail: String) -> RecordingStartFailure {
        RecordingStartFailure(
            title: "Could not start recording",
            message: "The audio input could not be started. Check that your microphone works and is not in use by another app, then try again." + detailsSuffix(detail),
            pane: nil
        )
    }

    /// nil means: show no alert (CancellationError, AudioCaptureError.alreadyRecording).
    static func make(error: Error, mic: PermissionState) -> RecordingStartFailure? {
        if error is CancellationError { return nil }
        let captureError = error as? AudioCaptureError
        if case .alreadyRecording? = captureError { return nil }
        if mic == .denied { return .micDenied }

        switch captureError {
        case .microphonePermissionDenied?:
            return .micDenied
        case .screenRecordingPermissionDenied?:
            return .screenDenied
        case .noMicrophoneFound?, .microphoneDisconnected?:
            return .noMicrophone
        case .noAudioSources?:
            return .noAudioSources
        case .diskFull?:
            return .diskFull
        case .fileCreationFailed(let d)?:
            return .fileCreation(detail: detail(for: error, associated: d))
        default:
            return .generic(detail: detail(for: error))
        }
    }

    /// First line of the message, trimmed, max 160 characters, "" if nothing useful.
    static func detail(for error: Error) -> String {
        let associated: String?
        switch error as? AudioCaptureError {
        case .audioEngineStartFailed(let s)?, .streamCreationFailed(let s)?,
             .fileCreationFailed(let s)?, .writeError(let s)?,
             .systemAudioCaptureFailed(let s)?, .microphoneCaptureFailed(let s)?:
            associated = s
        default:
            associated = nil
        }
        return detail(for: error, associated: associated)
    }

    private static func detail(for error: Error, associated: String?) -> String {
        let source = associated ?? error.localizedDescription
        let firstLine = source.components(separatedBy: .newlines).first ?? ""
        let trimmed = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(160))
    }

    private static func detailsSuffix(_ detail: String) -> String {
        detail.isEmpty ? "" : "\n\nDetails: \(detail)"
    }
}

nonisolated enum StartRetryPolicy {
    static let delay: TimeInterval = 1.0

    /// attempt is 1-based.
    static func shouldRetry(error: Error, attempt: Int) -> Bool {
        guard attempt == 1 else { return false }
        if error is CancellationError { return false }
        guard let captureError = error as? AudioCaptureError else { return true }
        switch captureError {
        case .audioEngineStartFailed, .invalidAudioFormat, .noAudioSources: return true
        default: return false
        }
    }
}
