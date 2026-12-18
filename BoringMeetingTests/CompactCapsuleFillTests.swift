import XCTest
@testable import BoringMeeting

/// Compact capsule fill color rules.
final class CompactCapsuleFillTests: XCTestCase {

    private let others: [CompactRecorderState] = [.starting, .recording(elapsed: "12:37"), .finishing,
                                                  .interrupted(message: "Microphone changed")]

    private func r(_ s: CompactRecorderState, rt: Bool = false, ic: Bool = false) -> CompactCapsuleFill {
        CompactCapsuleFill.resolve(state: s, reduceTransparency: rt, increaseContrast: ic)
    }

    func testIdleIsReadyGreenTintOverMaterial() {
        XCTAssertEqual(r(.idle), .materialTint(.readySoftTint))
    }

    func testOtherStatesKeepNeutralTint() {
        for s in others { XCTAssertEqual(r(s), .materialTint(.tint), "\(s)") }
    }

    func testReduceTransparencyIdleUsesOpaqueReadyToken() {
        XCTAssertEqual(r(.idle, rt: true), .opaqueToken(.readySoftOpaque))
    }

    func testReduceTransparencyOtherStatesUseWindowBackground() {
        for s in others { XCTAssertEqual(r(s, rt: true), .opaqueSystem(.windowBackground), "\(s)") }
    }

    func testIncreaseContrastDoesNotChangeTheCase() {
        for s in [CompactRecorderState.idle] + others {
            for rt in [false, true] {
                XCTAssertEqual(r(s, rt: rt, ic: true), r(s, rt: rt, ic: false), "\(s) rt=\(rt)")
            }
        }
    }

    func testResolveIsIdempotent() {
        XCTAssertEqual(r(.idle, rt: true), r(.idle, rt: true))
    }
}
