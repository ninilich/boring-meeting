import XCTest
@testable import BoringMeeting

/// S1 of device-change-resilience: pure MicFormatPlan decisions (U1-U4).
final class DeviceChangeResilienceTests: XCTestCase {
    private func spec(_ rate: Double, _ ch: UInt32) -> AudioFormatSpec {
        AudioFormatSpec(sampleRate: rate, channels: ch)
    }

    // MARK: constants

    func testConstants() {
        XCTAssertEqual(MicFormatPlan.maxFileChannels, 2)
        XCTAssertEqual(MicFormatPlan.supportedRates, 8_000...192_000)
    }

    // MARK: U1 fileSpec

    func testFileSpecKeepsMono() {
        XCTAssertEqual(MicFormatPlan.fileSpec(forStart: spec(48_000, 1)), spec(48_000, 1))
    }

    func testFileSpecKeepsStereo() {
        XCTAssertEqual(MicFormatPlan.fileSpec(forStart: spec(44_100, 2)), spec(44_100, 2))
    }

    func testFileSpecClampsChannelsToTwo() {
        XCTAssertEqual(MicFormatPlan.fileSpec(forStart: spec(48_000, 4)), spec(48_000, 2))
        XCTAssertEqual(MicFormatPlan.fileSpec(forStart: spec(48_000, 3)), spec(48_000, 2))
        XCTAssertEqual(MicFormatPlan.fileSpec(forStart: spec(48_000, 64)), spec(48_000, 2))
    }

    func testFileSpecInvalidReturnsNil() {
        XCTAssertNil(MicFormatPlan.fileSpec(forStart: spec(0, 1)))
        XCTAssertNil(MicFormatPlan.fileSpec(forStart: spec(48_000, 0)))
        XCTAssertNil(MicFormatPlan.fileSpec(forStart: spec(-48_000, 1)))
        XCTAssertNil(MicFormatPlan.fileSpec(forStart: spec(.nan, 1)))
        XCTAssertNil(MicFormatPlan.fileSpec(forStart: spec(.infinity, 1)))
    }

    // MARK: U2 decide

    func testDecideEqualIsDirect() {
        XCTAssertEqual(MicFormatPlan.decide(file: spec(48_000, 1), incoming: spec(48_000, 1)), .direct)
        XCTAssertEqual(MicFormatPlan.decide(file: spec(44_100, 2), incoming: spec(44_100, 2)), .direct)
    }

    func testDecideRateDiffersMonoToMono() {
        XCTAssertEqual(MicFormatPlan.decide(file: spec(48_000, 1), incoming: spec(16_000, 1)),
                       .convert(channelMap: [0]))
    }

    func testDecideMonoToStereoFile() {
        XCTAssertEqual(MicFormatPlan.decide(file: spec(48_000, 2), incoming: spec(48_000, 1)),
                       .convert(channelMap: [0, 0]))
    }

    func testDecideThreeChannelsIntoStereoFile() {
        XCTAssertEqual(MicFormatPlan.decide(file: spec(48_000, 2), incoming: spec(48_000, 3)),
                       .convert(channelMap: [0, 1]))
    }

    func testDecideFourChannelsIntoMonoFile() {
        XCTAssertEqual(MicFormatPlan.decide(file: spec(48_000, 1), incoming: spec(48_000, 4)),
                       .convert(channelMap: [0]))
    }

    func testDecideChannelsDifferSameRateConverts() {
        if case .convert = MicFormatPlan.decide(file: spec(48_000, 1), incoming: spec(48_000, 2)) {} else {
            XCTFail("channel difference must convert")
        }
    }

    func testDecideRejectsInvalidIncoming() {
        let file = spec(48_000, 1)
        XCTAssertEqual(MicFormatPlan.decide(file: file, incoming: spec(0, 1)), .reject)
        XCTAssertEqual(MicFormatPlan.decide(file: file, incoming: spec(500_000, 1)), .reject)
        XCTAssertEqual(MicFormatPlan.decide(file: file, incoming: spec(48_000, 0)), .reject)
        XCTAssertEqual(MicFormatPlan.decide(file: file, incoming: spec(7_999, 1)), .reject)
        XCTAssertEqual(MicFormatPlan.decide(file: file, incoming: spec(192_001, 1)), .reject)
        XCTAssertEqual(MicFormatPlan.decide(file: file, incoming: spec(.nan, 1)), .reject)
        XCTAssertEqual(MicFormatPlan.decide(file: file, incoming: spec(-16_000, 1)), .reject)
    }

    func testDecideAcceptsRangeBoundaries() {
        let file = spec(48_000, 1)
        XCTAssertNotEqual(MicFormatPlan.decide(file: file, incoming: spec(8_000, 1)), .reject)
        XCTAssertNotEqual(MicFormatPlan.decide(file: file, incoming: spec(192_000, 1)), .reject)
    }

    func testDecideIsRepeatable() {
        let a = MicFormatPlan.decide(file: spec(48_000, 2), incoming: spec(16_000, 1))
        let b = MicFormatPlan.decide(file: spec(48_000, 2), incoming: spec(16_000, 1))
        XCTAssertEqual(a, b)
    }

    // MARK: U3 channelMap

    func testChannelMapAllCombinations() {
        for inCh in UInt32(1)...8 {
            for outCh in UInt32(1)...2 {
                let map = MicFormatPlan.channelMap(from: inCh, to: outCh)
                XCTAssertEqual(map.count, Int(outCh), "in \(inCh) out \(outCh)")
                for idx in map {
                    XCTAssertTrue(idx >= 0 && idx < Int(inCh), "index \(idx) out of input range \(inCh)")
                }
                if outCh == 1 {
                    XCTAssertEqual(map, [0])
                } else if inCh == 1 {
                    XCTAssertEqual(map, [0, 0])
                } else {
                    XCTAssertEqual(map, [0, 1])
                }
            }
        }
    }

    // MARK: U4 outputCapacity

    func testOutputCapacityUpsample() {
        XCTAssertGreaterThanOrEqual(MicFormatPlan.outputCapacity(inputFrames: 4096, inRate: 16_000, outRate: 48_000), 12_288)
    }

    func testOutputCapacityNeverZero() {
        XCTAssertGreaterThan(MicFormatPlan.outputCapacity(inputFrames: 0, inRate: 48_000, outRate: 48_000), 0)
        XCTAssertGreaterThan(MicFormatPlan.outputCapacity(inputFrames: 1, inRate: 192_000, outRate: 8_000), 0)
    }

    func testOutputCapacityDownsampleCoversExactLength() {
        // 44.1k -> 16k, 4410 frames = 1600 exact output frames
        XCTAssertGreaterThanOrEqual(MicFormatPlan.outputCapacity(inputFrames: 4410, inRate: 44_100, outRate: 16_000), 1600)
    }

    func testOutputCapacityEqualRateAtLeastInput() {
        XCTAssertGreaterThanOrEqual(MicFormatPlan.outputCapacity(inputFrames: 512, inRate: 48_000, outRate: 48_000), 512)
    }
}
