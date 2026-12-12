import Foundation

/// Decides whether a start attempt may proceed once the microphone and system audio outcomes are known.
nonisolated enum StartPlan {
    enum Outcome: Equatable { case proceed, failNoSources }

    /// micAbsent: the mic start threw exactly `noMicrophoneFound`. systemStarted: the system audio start succeeded.
    /// Other mic errors never reach this function (they stay fatal).
    static func decide(micAbsent: Bool, systemStarted: Bool) -> Outcome {
        micAbsent && !systemStarted ? .failNoSources : .proceed
    }
}

/// Decides how a stopped recording is turned into one file, from the track files that exist.
nonisolated enum StopTrackPlan {
    enum Plan: Equatable { case mix, micOnly, systemOnly, none }

    static func decide(micFileExists: Bool, systemFileExists: Bool) -> Plan {
        switch (micFileExists, systemFileExists) {
        case (true, true): return .mix
        case (true, false): return .micOnly
        case (false, true): return .systemOnly
        case (false, false): return .none
        }
    }
}
