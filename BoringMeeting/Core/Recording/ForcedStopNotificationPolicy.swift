import Foundation

/// A local notification when a forced stop happens while the user is not looking at the main window.
nonisolated enum ForcedStopNotificationPolicy {
    static let title = "Recording stopped"

    /// All `StopReason`s are forced stops (a user stop never produces one). Notify when the app is not active
    /// or the main window is not visible (background, or compact panel only). Storage-error stops included.
    static func shouldNotify(reason: StopReason, appIsActive: Bool, mainWindowVisible: Bool) -> Bool {
        !(appIsActive && mainWindowVisible)
    }

    /// Title and body of the notification. The body is only the stop message: no recording content.
    static func content(for reason: StopReason, saved: Bool = true) -> (title: String, body: String) {
        (title, SourceLossPolicy.message(for: reason, saved: saved))
    }
}
