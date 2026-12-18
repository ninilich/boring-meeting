import XCTest
@testable import BoringMeeting

final class AutoCompactPolicyTests: XCTestCase {

    private func ctx(enabled: Bool = true,
                     mode: CompactMode = .full,
                     phase: RecordingPhase = .recording,
                     terminationPending: Bool = false,
                     window: MainWindowState = .visible,
                     sheet: Bool = false) -> AutoCompactContext {
        AutoCompactContext(enabled: enabled, mode: mode, phase: phase,
                           terminationPending: terminationPending,
                           mainWindow: window, mainWindowHasSheet: sheet)
    }

    private func decide(_ c: AutoCompactContext) -> AutoCompactDecision {
        AutoCompactPolicy.onRecordingStarted(c)
    }

    // MARK: enters when all conditions hold

    func testA1EnabledFullRecordingVisibleNoSheetEnters() {
        XCTAssertEqual(decide(ctx()), .enter)
    }

    // MARK: setting disabled

    func testA2DisabledNone() {
        XCTAssertEqual(decide(ctx(enabled: false)), .none)
    }

    // MARK: already compact

    func testA3AlreadyCompactNone() {
        XCTAssertEqual(decide(ctx(mode: .compact)), .none)
    }

    // MARK: non-recording phases

    func testA4NonRecordingPhasesNone() {
        for phase in [RecordingPhase.idle, .starting, .stopping] {
            XCTAssertEqual(decide(ctx(phase: phase)), .none, "phase \(phase)")
        }
    }

    // MARK: termination pending

    func testA5TerminationPendingNone() {
        XCTAssertEqual(decide(ctx(terminationPending: true)), .none)
    }

    // MARK: full screen

    func testA6FullScreenNone() {
        XCTAssertEqual(decide(ctx(window: .fullScreen)), .none)
    }

    func testA6SheetAttachedNone() {
        XCTAssertEqual(decide(ctx(sheet: true)), .none)
    }

    func testA6FullScreenAndSheetNone() {
        XCTAssertEqual(decide(ctx(window: .fullScreen, sheet: true)), .none)
    }

    // MARK: hidden or miniaturized window

    func testA7NoneHiddenMiniaturizedEnter() {
        for w in [MainWindowState.none, .hidden, .miniaturized, .visible] {
            XCTAssertEqual(decide(ctx(window: w)), .enter, "window \(w)")
        }
    }

    // MARK: Adversarial / exhaustive

    func testEnterOnlyWhenAllConditionsHold() {
        let windows: [MainWindowState] = [.none, .hidden, .visible, .miniaturized, .fullScreen]
        let modes: [CompactMode] = [.full, .compact]
        let phases: [RecordingPhase] = [.idle, .starting, .recording, .stopping]
        for enabled in [true, false] {
            for mode in modes {
                for phase in phases {
                    for term in [true, false] {
                        for w in windows {
                            for sheet in [true, false] {
                                let expected: AutoCompactDecision =
                                    (enabled && mode == .full && phase == .recording
                                     && !term && w != .fullScreen && !sheet) ? .enter : .none
                                let c = ctx(enabled: enabled, mode: mode, phase: phase,
                                            terminationPending: term, window: w, sheet: sheet)
                                XCTAssertEqual(decide(c), expected, "\(c)")
                            }
                        }
                    }
                }
            }
        }
    }

    func testRepeatedCallsAreIdempotent() {
        let c = ctx()
        XCTAssertEqual(decide(c), .enter)
        XCTAssertEqual(decide(c), .enter)
        XCTAssertEqual(decide(c), .enter)
    }

    func testContextEquatable() {
        XCTAssertEqual(ctx(), ctx())
        XCTAssertNotEqual(ctx(), ctx(enabled: false))
        XCTAssertNotEqual(ctx(window: .hidden), ctx(window: .visible))
    }

    // MARK: setting default
    // AppSettings has a private init (singleton only), so a fresh instance cannot be built:
    // default-on-first-launch is checked only when the key is absent in the test host's defaults.

    private let key = "autoCompactOnRecordingStart"

    func testA8SettingDefaultFalseWhenKeyAbsent() throws {
        try XCTSkipIf(UserDefaults.standard.object(forKey: key) != nil,
                      "key already stored in test host defaults; default not observable")
        XCTAssertFalse(AppSettings.shared.autoCompactOnRecordingStart)
    }

    func testA8SettingPersistsAndRoundTrips() {
        let settings = AppSettings.shared
        let original = settings.autoCompactOnRecordingStart
        defer { settings.autoCompactOnRecordingStart = original }

        settings.autoCompactOnRecordingStart = true
        XCTAssertTrue(settings.autoCompactOnRecordingStart)
        XCTAssertTrue(UserDefaults.standard.bool(forKey: key))

        settings.autoCompactOnRecordingStart = false
        XCTAssertFalse(settings.autoCompactOnRecordingStart)
        XCTAssertFalse(UserDefaults.standard.bool(forKey: key))
    }

    func testA8RepeatedSetIsIdempotent() {
        let settings = AppSettings.shared
        let original = settings.autoCompactOnRecordingStart
        defer { settings.autoCompactOnRecordingStart = original }
        settings.autoCompactOnRecordingStart = true
        settings.autoCompactOnRecordingStart = true
        XCTAssertTrue(UserDefaults.standard.bool(forKey: key))
    }
}
