import XCTest
@testable import BoringMeeting

final class StartPlanTests: XCTestCase {
    private let all: [SourceStartResult] = [.started, .absent, .failed]

    func testFullTable() {
        let expected: [(SourceStartResult, SourceStartResult, StartPlan.Outcome)] = [
            (.started, .started, .proceed),
            (.started, .absent, .proceed),
            (.started, .failed, .proceed),
            (.absent, .started, .proceed),
            (.absent, .absent, .failNoSources),
            (.absent, .failed, .failNoSources),
            (.failed, .started, .failMic),
            (.failed, .absent, .failMic),
            (.failed, .failed, .failMic),
        ]
        XCTAssertEqual(expected.count, all.count * all.count)
        for (mic, system, outcome) in expected {
            XCTAssertEqual(StartPlan.decide(mic: mic, system: system), outcome, "mic \(mic) system \(system)")
        }
    }

    func testMicFailedAlwaysFailsMic() {
        for s in all {
            XCTAssertEqual(StartPlan.decide(mic: .failed, system: s), .failMic)
        }
    }

    func testMicStartedAlwaysProceeds() {
        for s in all {
            XCTAssertEqual(StartPlan.decide(mic: .started, system: s), .proceed)
        }
    }

    func testMicAbsentSystemOnly() {
        XCTAssertEqual(StartPlan.decide(mic: .absent, system: .started), .proceed)
        XCTAssertEqual(StartPlan.decide(mic: .absent, system: .absent), .failNoSources)
        XCTAssertEqual(StartPlan.decide(mic: .absent, system: .failed), .failNoSources)
    }

    func testIdempotent() {
        for m in all {
            for s in all {
                XCTAssertEqual(StartPlan.decide(mic: m, system: s), StartPlan.decide(mic: m, system: s))
            }
        }
    }
}
