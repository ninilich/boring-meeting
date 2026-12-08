import Foundation

/// Result of trying to start one capture source. `absent` = no input device / no display.
nonisolated enum SourceStartResult: Equatable {
    case started, absent, failed
}

/// Decides whether a recording may start, given what happened to each source.
nonisolated enum StartPlan {
    enum Outcome: Equatable {
        case proceed
        /// Nothing to record: throw `AudioCaptureError.noAudioSources`.
        case failNoSources
        /// Rethrow the microphone error.
        case failMic
    }

    static func decide(mic: SourceStartResult, system: SourceStartResult) -> Outcome {
        switch mic {
        case .started:
            return .proceed
        case .failed:
            return .failMic
        case .absent:
            return system == .started ? .proceed : .failNoSources
        }
    }
}

/// Size of a written track file.
nonisolated struct TrackInfo: Equatable {
    let bytes: Int64
    let frames: Int64

    init(bytes: Int64, frames: Int64) {
        self.bytes = bytes
        self.frames = frames
    }
}

/// Decides which track files make up the result when the recording stops.
nonisolated enum StopTrackPlan {
    enum Plan: Equatable {
        /// Both tracks present: mix them.
        case mix
        /// Return this track's file; delete the `discard` file if given.
        case single(CaptureSource, discard: CaptureSource?)
        /// Nothing was written.
        case none
    }

    /// nil means the file/writer does not exist. "Empty" means `frames == 0`.
    static func plan(mic: TrackInfo?, system: TrackInfo?) -> Plan {
        switch (mic, system) {
        case (nil, nil):
            return .none
        case (.some, nil):
            return .single(.microphone, discard: nil)
        case (nil, .some):
            return .single(.systemAudio, discard: nil)
        case (.some(let m), .some(let s)):
            if m.frames == 0 && s.frames > 0 { return .single(.systemAudio, discard: .microphone) }
            if s.frames == 0 && m.frames > 0 { return .single(.microphone, discard: .systemAudio) }
            return .mix
        }
    }
}
