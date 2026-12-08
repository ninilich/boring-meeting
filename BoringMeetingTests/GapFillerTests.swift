import XCTest
import AVFoundation
@testable import BoringMeeting

/// Pure `GapFiller` and timestamp gap filling in `AudioFileWriter`.
/// Threshold 0.25 s (strict >), GapFiller.maxGap as the clock-anomaly bound, chunks <= 1 s.
final class GapFillerTests: XCTestCase {
    private let rate = 48_000.0

    private func decide(first: Double = 100, frames: Int64 = 48_000, rate: Double = 48_000, at t: Double) -> GapFiller.Decision {
        GapFiller.decide(firstTime: first, framesWritten: frames, sampleRate: rate, bufferTime: t)
    }

    /// Asserts insertSilence with a frame count within `tol` of `expected`.
    private func assertInsert(_ d: GapFiller.Decision, about expected: Double, tol: Int64 = 2, file: StaticString = #filePath, line: UInt = #line) {
        guard case .insertSilence(let n) = d else { return XCTFail("expected insertSilence, got \(d)", file: file, line: line) }
        XCTAssertLessThanOrEqual(abs(n - Int64(expected)), tol, "frames \(n) vs \(expected)", file: file, line: line)
    }

    // MARK: decide

    func testConstants() {
        XCTAssertEqual(GapFiller.threshold, 0.25)
        XCTAssertGreaterThan(GapFiller.maxGap, GapFiller.threshold)
        XCTAssertLessThanOrEqual(GapFiller.maxGap, 3600) // a sane clock-anomaly bound, not hours
    }

    func testContiguousIsWrite() {
        // first 100, 1 s written -> expected 101.
        XCTAssertEqual(decide(at: 101), .write)
    }

    func testTinyJitterIsWrite() {
        for j in [-0.01, -0.001, 0.001, 0.01, 0.1, 0.2, -0.2] {
            XCTAssertEqual(decide(at: 101 + j), .write, "jitter \(j)")
        }
    }

    func testGapExactlyThresholdIsWrite() {
        XCTAssertEqual(decide(first: 0, frames: 48_000, at: 1.25), .write)
        XCTAssertEqual(decide(first: 0, frames: 48_000, at: 0.75), .write)
    }

    func testGapAboveThresholdInsertsSilence() {
        assertInsert(decide(first: 0, frames: 48_000, at: 1.5), about: 0.5 * rate)
        assertInsert(decide(at: 101.3), about: 0.3 * rate)
        assertInsert(decide(first: 0, frames: 48_000, at: 3.0), about: 2.0 * rate)
    }

    func testSilenceFramesUseGivenRate() {
        assertInsert(decide(first: 0, frames: 16_000, rate: 16_000, at: 1.5), about: 0.5 * 16_000)
        assertInsert(decide(first: 0, frames: 44_100, rate: 44_100, at: 1.5), about: 0.5 * 44_100)
    }

    func testNegativeGapBeyondThresholdIsDropDuplicate() {
        XCTAssertEqual(decide(at: 100.7), .dropDuplicate)
        XCTAssertEqual(decide(at: 50), .dropDuplicate)
    }

    func testFirstBufferAnchorsTimeline() {
        // Nothing written yet: expected == first, so a buffer at first is a plain write.
        XCTAssertEqual(decide(first: 500, frames: 0, at: 500), .write)
    }

    func testMaxGapBoundary() {
        // Just inside maxGap fills, beyond it does not.
        let inside = decide(first: 0, frames: 0, at: GapFiller.maxGap - 1)
        if case .insertSilence = inside {} else { XCTFail("expected insertSilence, got \(inside)") }
        XCTAssertEqual(decide(first: 0, frames: 0, at: GapFiller.maxGap + 1), .write)
        XCTAssertEqual(decide(first: 0, frames: 0, at: 1e9), .write)
    }

    func testNonFiniteInputsAreWrite() {
        XCTAssertEqual(decide(at: .nan), .write)
        XCTAssertEqual(decide(at: .infinity), .write)
        XCTAssertEqual(decide(at: -.infinity), .write)
        XCTAssertEqual(decide(first: .nan, at: 101), .write)
        XCTAssertEqual(decide(first: .infinity, at: 101), .write)
    }

    func testInvalidRateIsWrite() {
        XCTAssertEqual(decide(rate: 0, at: 105), .write)
        XCTAssertEqual(decide(rate: -48_000, at: 105), .write)
        XCTAssertEqual(decide(rate: .nan, at: 105), .write)
        XCTAssertEqual(decide(rate: .infinity, at: 105), .write)
    }

    func testDecideIsIdempotent() {
        let a = decide(at: 102)
        for _ in 0..<5 { XCTAssertEqual(decide(at: 102), a) }
    }

    func testNegativeTimesDoNotCrash() {
        // Negative host seconds are arithmetic only; result must be a defined decision (no trap).
        _ = decide(first: -10, frames: 0, at: -5)
        _ = decide(first: 0, frames: 0, at: -1)
        _ = decide(first: 0, frames: -1, at: 1)
    }

    // MARK: clock-domain sanity

    func testIsUsableWithinTolerance() {
        XCTAssertEqual(GapFiller.clockTolerance, 5)
        XCTAssertTrue(GapFiller.isUsable(presentation: 100, host: 100))
        XCTAssertTrue(GapFiller.isUsable(presentation: 100, host: 102))
        XCTAssertTrue(GapFiller.isUsable(presentation: 102, host: 100))
        XCTAssertTrue(GapFiller.isUsable(presentation: 100, host: 105)) // boundary inclusive
        XCTAssertTrue(GapFiller.isUsable(presentation: 100, host: 130, tolerance: 60))
    }

    func testIsUsableFarOffOrInvalid() {
        XCTAssertFalse(GapFiller.isUsable(presentation: 100, host: 106))
        XCTAssertFalse(GapFiller.isUsable(presentation: 1, host: 1_000_000))
        XCTAssertFalse(GapFiller.isUsable(presentation: 100, host: 130, tolerance: 10))
        XCTAssertFalse(GapFiller.isUsable(presentation: .nan, host: 100))
        XCTAssertFalse(GapFiller.isUsable(presentation: 100, host: .nan))
        XCTAssertFalse(GapFiller.isUsable(presentation: .infinity, host: .infinity))
        XCTAssertFalse(GapFiller.isUsable(presentation: -1, host: 0))
        XCTAssertFalse(GapFiller.isUsable(presentation: 1, host: -1))
    }

    // MARK: chunks

    func testChunksSplit() {
        XCTAssertEqual(GapFiller.chunks(120_000, maxChunk: 48_000), [48_000, 48_000, 24_000])
    }

    func testChunksZeroAndNegativeAreEmpty() {
        XCTAssertEqual(GapFiller.chunks(0, maxChunk: 48_000), [])
        XCTAssertEqual(GapFiller.chunks(-5, maxChunk: 48_000), [])
    }

    func testChunksExactMultipleAndSmall() {
        XCTAssertEqual(GapFiller.chunks(96_000, maxChunk: 48_000), [48_000, 48_000])
        XCTAssertEqual(GapFiller.chunks(10, maxChunk: 48_000), [10])
        XCTAssertEqual(GapFiller.chunks(48_000, maxChunk: 48_000), [48_000])
    }

    func testChunksSumAndBound() {
        for total: Int64 in [1, 47_999, 48_001, 1_000_003] {
            let c = GapFiller.chunks(total, maxChunk: 48_000)
            XCTAssertEqual(c.reduce(0, +), total)
            XCTAssertTrue(c.allSatisfy { $0 > 0 && $0 <= 48_000 })
        }
    }

    // MARK: maxGap parameter (late-source alignment)

    func testExplicitDefaultMaxGapEqualsOmitted() {
        for t in [101.0, 101.3, 100.7, 100 + GapFiller.maxGap - 1, 100 + GapFiller.maxGap + 1000] {
            let omitted = GapFiller.decide(firstTime: 100, framesWritten: 0, sampleRate: 48_000, bufferTime: t)
            let explicit = GapFiller.decide(firstTime: 100, framesWritten: 0, sampleRate: 48_000, bufferTime: t, maxGap: GapFiller.maxGap)
            XCTAssertEqual(omitted, explicit, "t=\(t)")
        }
    }

    func testGapBeyondDefaultIsWriteButFilledWithLargerMaxGap() {
        let gap = GapFiller.maxGap + 60 // 11 min with the default
        XCTAssertEqual(decide(first: 0, frames: 0, at: gap), .write)
        let d = GapFiller.decide(firstTime: 0, framesWritten: 0, sampleRate: rate, bufferTime: gap, maxGap: 24 * 3600)
        assertInsert(d, about: gap * rate, tol: 4)
    }

    func testGapBeyondLargerMaxGapIsStillWrite() {
        let d = GapFiller.decide(firstTime: 0, framesWritten: 0, sampleRate: rate, bufferTime: 7200, maxGap: 3600)
        XCTAssertEqual(d, .write)
    }

    func testSmallerMaxGapStopsFillingEarlier() {
        let d = GapFiller.decide(firstTime: 0, framesWritten: 0, sampleRate: rate, bufferTime: 5, maxGap: 1)
        XCTAssertEqual(d, .write)
    }

    func testLargerMaxGapKeepsThresholdAndDuplicateRules() {
        XCTAssertEqual(GapFiller.decide(firstTime: 0, framesWritten: 48_000, sampleRate: rate, bufferTime: 1.25, maxGap: 86_400), .write)
        XCTAssertEqual(GapFiller.decide(firstTime: 100, framesWritten: 48_000, sampleRate: rate, bufferTime: 100.7, maxGap: 86_400), .dropDuplicate)
    }
}

/// Writer with timestamps. Synthetic buffers, temp dir, injected host times.
final class GapFillerWriterTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gfw-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeBuffer(rate: Double = 48_000, seconds: Double = 1, value: Float = 0.5) throws -> AVAudioPCMBuffer {
        let fmt = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false))
        let frames = AVAudioFrameCount(rate * seconds)
        let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames))
        buf.frameLength = frames
        let data = try XCTUnwrap(buf.floatChannelData)
        for i in 0..<Int(frames) { data[0][i] = value }
        return buf
    }

    private func at(_ seconds: Double) -> AVAudioTime {
        AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: seconds))
    }

    private func newWriter(_ name: String = "t.caf", rate: Double = 48_000) throws -> (AudioFileWriter, URL) {
        let url = dir.appendingPathComponent(name)
        let w = try AudioFileWriter(url: url, sampleRate: rate, channels: 1)
        try w.start()
        return (w, url)
    }

    private func length(_ url: URL) throws -> Int64 { try AVAudioFile(forReading: url).length }

    private func samples(_ url: URL) throws -> [Float] {
        let f = try AVAudioFile(forReading: url)
        let n = AVAudioFrameCount(f.length)
        guard n > 0 else { return [] }
        let b = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: n))
        try f.read(into: b)
        let p = try XCTUnwrap(b.floatChannelData)
        return (0..<Int(b.frameLength)).map { p[0][$0] }
    }

    // gap filling
    func testGapIsFilledWithSilence() throws {
        let (w, url) = try newWriter()
        let t0 = 1_000.0
        w.write(try makeBuffer(), at: at(t0))
        w.write(try makeBuffer(), at: at(t0 + 3))
        w.finalize()
        XCTAssertEqual(Double(try length(url)), 4 * 48_000, accuracy: 480) // ~10 ms for host-time rounding
        let s = try samples(url)
        guard s.count >= 3 * 48_000 else { return XCTFail("too short: \(s.count)") }
        XCTAssertEqual(s[24_000], 0.5, accuracy: 1e-4)          // first second is signal
        XCTAssertEqual(s[48_000 + 24_000], 0, accuracy: 1e-6)    // gap is silence
        XCTAssertEqual(s[2 * 48_000 + 24_000], 0, accuracy: 1e-6)
        XCTAssertEqual(s[s.count - 100], 0.5, accuracy: 1e-4)    // second signal at the end
    }

    func testSameWithoutTimeIsPlainAppend() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer())
        w.write(try makeBuffer())
        w.finalize()
        XCTAssertEqual(try length(url), 96_000)
    }

    func testContiguousTimedBuffersAreIdenticalToUntimed() throws {
        let (a, ua) = try newWriter("a.caf")
        let (b, ub) = try newWriter("b.caf")
        for i in 0..<10 {
            a.write(try makeBuffer(seconds: 0.1), at: at(50 + Double(i) * 0.1))
            b.write(try makeBuffer(seconds: 0.1))
        }
        a.finalize(); b.finalize()
        XCTAssertEqual(try length(ua), try length(ub))
        XCTAssertEqual(try samples(ua), try samples(ub))
    }

    func testJitterBelowThresholdInsertsNothing() throws {
        let (w, url) = try newWriter()
        let jitter = [0.0, 0.02, -0.02, 0.1, -0.1, 0.2]
        var t = 50.0
        for j in jitter {
            w.write(try makeBuffer(seconds: 0.1), at: at(t + j))
            t += 0.1
        }
        w.finalize()
        XCTAssertEqual(try length(url), Int64(jitter.count) * 4_800)
    }

    func testGapJustUnderThresholdIgnoredJustOverFilled() throws {
        let (a, ua) = try newWriter("a.caf")
        a.write(try makeBuffer(), at: at(10))
        a.write(try makeBuffer(), at: at(11.2))   // gap 0.2 s
        a.finalize()
        XCTAssertEqual(try length(ua), 96_000)

        let (b, ub) = try newWriter("b.caf")
        b.write(try makeBuffer(), at: at(10))
        b.write(try makeBuffer(), at: at(11.4))   // gap 0.4 s
        b.finalize()
        XCTAssertEqual(Double(try length(ub)), 96_000 + 0.4 * 48_000, accuracy: 480)
    }

    func testFirstBufferAnchorsEvenWithLargeHostTime() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer(), at: at(900_000)) // no leading silence for the first buffer
        w.finalize()
        XCTAssertEqual(try length(url), 48_000)
    }

    func testHugeGapIsNotFilled() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer(), at: at(100))
        w.write(try makeBuffer(), at: at(100 + GapFiller.maxGap + 60))
        w.finalize()
        XCTAssertEqual(try length(url), 96_000)
    }

    // Review follow-ups: re-anchoring.
    func testBeyondMaxGapIsWrittenAndReanchored() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer(), at: at(100))
        w.write(try makeBuffer(), at: at(100 + 5 * 3600)) // beyond maxGap: no fill, re-anchor here
        w.write(try makeBuffer(), at: at(101))            // contiguous with the first anchor, far backwards of the new one
        w.finalize()
        XCTAssertEqual(try length(url), 3 * 48_000, "third buffer must not be dropped")
    }

    func testReanchorAfterBeyondMaxGapThenContiguousContinues() throws {
        let (w, url) = try newWriter()
        let far = 100 + 5 * 3600.0
        w.write(try makeBuffer(), at: at(100))
        w.write(try makeBuffer(), at: at(far))
        w.write(try makeBuffer(), at: at(far + 1)) // contiguous after the re-anchor
        w.finalize()
        XCTAssertEqual(try length(url), 3 * 48_000)
    }

    func testPersistentBackwardOffsetReanchorsAfterAboutOneSecond() throws {
        let (w, url) = try newWriter()
        for i in 0..<5 { w.write(try makeBuffer(), at: at(100 + Double(i))) } // 5 s, expected next 105
        for k in 0..<30 { w.write(try makeBuffer(seconds: 0.1), at: at(75 + Double(k) * 0.1)) } // 3 s offset by -30 s
        w.finalize()
        let n = Double(try length(url))
        // ~1 s dropped, ~2 s kept: total ~7 s. Not 5 s (never re-anchored) and not 8 s (nothing dropped).
        XCTAssertGreaterThan(n, 5 * 48_000 + 1.5 * 48_000)
        XCTAssertLessThan(n, 5 * 48_000 + 2.3 * 48_000)
    }

    func testShortBackwardOverlapIsDroppedWithoutReanchor() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer(), at: at(100))
        w.write(try makeBuffer(seconds: 0.1), at: at(100.7)) // -0.3 s: dropped, well under 1 s of drops
        w.write(try makeBuffer(), at: at(101))               // still on the original timeline
        w.finalize()
        XCTAssertEqual(try length(url), 96_000)
    }

    func testOverlapDoesNotDuplicateOrCrash() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer(), at: at(100))
        w.write(try makeBuffer(seconds: 0.2), at: at(100))    // duplicate timestamp, short
        w.write(try makeBuffer(seconds: 0.2), at: at(99.5))   // slightly backward, short
        w.write(try makeBuffer(), at: at(101))                // continues where the first one ended
        w.finalize()
        XCTAssertEqual(try length(url), 96_000, "short duplicates by timestamp must be dropped")
    }

    // timestamps
    func testInvalidHostTimeIsPlainAppend() throws {
        let (w, url) = try newWriter()
        let invalid = AVAudioTime(sampleTime: 12_345, atRate: 48_000) // isHostTimeValid == false
        XCTAssertFalse(invalid.isHostTimeValid)
        w.write(try makeBuffer(), at: invalid)
        w.write(try makeBuffer(), at: invalid)
        w.write(try makeBuffer(), at: nil)
        w.finalize()
        XCTAssertEqual(try length(url), 3 * 48_000)
    }

    func testInvalidTimeBetweenValidOnesDoesNotBreakAnchor() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer(), at: at(10))
        w.write(try makeBuffer(), at: AVAudioTime(sampleTime: 0, atRate: 48_000))
        w.write(try makeBuffer(), at: at(12)) // expected 12.0 -> contiguous
        w.finalize()
        let n = try length(url)
        XCTAssertGreaterThanOrEqual(n, 3 * 48_000)
        XCTAssertLessThanOrEqual(n, 3 * 48_000 + 480)
    }

    func testTimestampZeroHostTimeDoesNotCrash() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer(), at: AVAudioTime(hostTime: 0))
        w.write(try makeBuffer(), at: AVAudioTime(hostTime: UInt64.max))
        w.finalize()
        // 0 s then ~584 years: anomalous jump, written without fill: exactly 2 s.
        XCTAssertEqual(try length(url), 96_000)
    }

    func testGapFillAtFileRateAfterRateChange() throws {
        let (w, url) = try newWriter() // file 48k
        w.write(try makeBuffer(rate: 48_000), at: at(10))
        w.write(try makeBuffer(rate: 16_000), at: at(12)) // 1 s gap, new format via converter
        w.finalize()
        let f = try AVAudioFile(forReading: url)
        XCTAssertEqual(f.processingFormat.sampleRate, 48_000)
        // 1 s + 1 s silence + 1 s converted
        XCTAssertEqual(Double(f.length), 3 * 48_000, accuracy: 2_500)
    }

    func testFinalizeTotalsAndRepeatedFinalize() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer(), at: at(5))
        w.write(try makeBuffer(), at: at(7))
        w.finalize()
        let first = try length(url)
        w.finalize() // idempotent
        w.write(try makeBuffer(), at: at(20)) // after finalize: ignored, no crash
        w.finalize()
        XCTAssertEqual(try length(url), first)
        XCTAssertEqual(Double(first), 3 * 48_000, accuracy: 480)
    }

    func testEmptyWriterFinalizes() throws {
        let (w, url) = try newWriter()
        w.finalize()
        XCTAssertEqual(try length(url), 0)
    }

    func testLargeGapSilenceIsWrittenInChunksWithoutError() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer(seconds: 0.1), at: at(0.5))
        w.write(try makeBuffer(seconds: 0.1), at: at(60.5)) // ~59.9 s gap
        w.finalize()
        XCTAssertEqual(Double(try length(url)), 60.1 * 48_000, accuracy: 960)
    }
}

/// SystemAudioCapture.audioTime(presentationSeconds:) mapping (pure static).
@MainActor
final class SystemAudioTimeMappingTests: XCTestCase {
    func testNilNaNNegativeInfiniteGiveNoHostTime() {
        for v in [nil, Double.nan, -1, -0.001, Double.infinity, -Double.infinity] as [Double?] {
            XCTAssertFalse(SystemAudioCapture.audioTime(presentationSeconds: v).isHostTimeValid, "\(String(describing: v))")
        }
    }

    func testValidSecondsGiveHostTimeRoundTrip() {
        for v in [0.0, 1.5, 12_345.678] {
            let t = SystemAudioCapture.audioTime(presentationSeconds: v)
            XCTAssertTrue(t.isHostTimeValid, "\(v)")
            XCTAssertEqual(AVAudioTime.seconds(forHostTime: t.hostTime), v, accuracy: 0.001)
        }
    }

    func testRepeatedCallsAreStable() {
        let a = SystemAudioCapture.audioTime(presentationSeconds: 42)
        let b = SystemAudioCapture.audioTime(presentationSeconds: 42)
        XCTAssertEqual(a.hostTime, b.hostTime)
    }
}
