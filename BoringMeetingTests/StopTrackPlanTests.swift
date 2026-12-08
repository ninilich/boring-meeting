import XCTest
@testable import BoringMeeting

final class StopTrackPlanTests: XCTestCase {
    private func track(bytes: Int64 = 1000, frames: Int64) -> TrackInfo {
        TrackInfo(bytes: bytes, frames: frames)
    }

    func testBothMissingWritesNothing() {
        XCTAssertEqual(StopTrackPlan.plan(mic: nil, system: nil), .none)
    }

    func testMicOnlyReturnsMic() {
        XCTAssertEqual(StopTrackPlan.plan(mic: track(frames: 48_000), system: nil), .single(.microphone, discard: nil))
    }

    func testSystemOnlyReturnsSystem() {
        XCTAssertEqual(StopTrackPlan.plan(mic: nil, system: track(frames: 48_000)), .single(.systemAudio, discard: nil))
    }

    func testSingleTrackKeptEvenWhenEmptyOrTiny() {
        XCTAssertEqual(StopTrackPlan.plan(mic: track(bytes: 0, frames: 0), system: nil), .single(.microphone, discard: nil))
        XCTAssertEqual(StopTrackPlan.plan(mic: nil, system: track(bytes: 0, frames: 0)), .single(.systemAudio, discard: nil))
        XCTAssertEqual(StopTrackPlan.plan(mic: nil, system: track(bytes: 10, frames: 1)), .single(.systemAudio, discard: nil))
    }

    func testBothWithAudioMix() {
        XCTAssertEqual(StopTrackPlan.plan(mic: track(frames: 100), system: track(frames: 200)), .mix)
    }

    func testEmptyMicDroppedWhenSystemHasAudio() {
        XCTAssertEqual(StopTrackPlan.plan(mic: track(bytes: 4096, frames: 0), system: track(frames: 100)),
                       .single(.systemAudio, discard: .microphone))
    }

    func testEmptySystemDroppedWhenMicHasAudio() {
        XCTAssertEqual(StopTrackPlan.plan(mic: track(frames: 100), system: track(bytes: 4096, frames: 0)),
                       .single(.microphone, discard: .systemAudio))
    }

    func testBothEmptyMixes() {
        XCTAssertEqual(StopTrackPlan.plan(mic: track(bytes: 0, frames: 0), system: track(bytes: 0, frames: 0)), .mix)
    }

    func testTinyNonZeroTrackKept() {
        XCTAssertEqual(StopTrackPlan.plan(mic: track(frames: 1), system: track(frames: 100)), .mix)
        XCTAssertEqual(StopTrackPlan.plan(mic: track(frames: 100), system: track(frames: 1)), .mix)
    }

    func testRepeatedCallsSameResult() {
        let m = track(frames: 0), s = track(frames: 5)
        XCTAssertEqual(StopTrackPlan.plan(mic: m, system: s), StopTrackPlan.plan(mic: m, system: s))
    }

    func testNegativeFramesDoNotCrash() {
        // adversarial: negative counts must not trap; result is not asserted beyond being a plan
        _ = StopTrackPlan.plan(mic: track(bytes: -1, frames: -1), system: track(frames: 10))
        _ = StopTrackPlan.plan(mic: track(bytes: Int64.max, frames: Int64.max), system: track(bytes: Int64.min, frames: Int64.min))
    }
}
