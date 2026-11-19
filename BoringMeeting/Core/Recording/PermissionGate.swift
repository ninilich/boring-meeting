import Foundation
import AVFoundation

nonisolated enum PermissionState: Equatable {
    case granted, denied, notDetermined

    init(avStatus: AVAuthorizationStatus) {
        switch avStatus {
        case .authorized: self = .granted
        case .denied, .restricted: self = .denied
        case .notDetermined: self = .notDetermined
        @unknown default: self = .denied
        }
    }

    init(screenPreflightGranted: Bool, requestedBefore: Bool) {
        if screenPreflightGranted {
            self = .granted
        } else if requestedBefore {
            self = .denied
        } else {
            self = .notDetermined
        }
    }
}

nonisolated enum PermissionGateOutcome: Equatable {
    case proceed
    /// No alert; the OS prompt is (about to be) on screen.
    case waitForSystemPrompt
    case blocked(RecordingStartFailure)
}

nonisolated enum PermissionGate {
    static func evaluate(mic: PermissionState, screen: PermissionState) -> PermissionGateOutcome {
        if mic == .denied { return .blocked(.micDenied) }
        if screen == .denied { return .blocked(.screenDenied) }
        if mic == .notDetermined || screen == .notDetermined { return .waitForSystemPrompt }
        return .proceed
    }
}
