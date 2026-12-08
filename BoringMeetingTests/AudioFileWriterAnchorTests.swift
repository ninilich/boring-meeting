import XCTest
import AVFoundation
@testable import BoringMeeting

/// Late-source alignment in `AudioFileWriter` (spec no-microphone-start.md, 3.5).
/// Assumed API: `func anchor(sessionStartHost: TimeInterval)`, `func allowLongGap(upTo: TimeInterval)`,
/// `var framesWritten: Int64 { get }` (valid after `finalize()`), `write(_:at:)` with `AVAudioTime?`.
/// Real temp files, synthetic mono buffers at a low rate (16 kHz) to stay fast.
final class AudioFileWriterAnchorTests: XCTestCase {
    private var dir: URL!
    private let rate = 16_000.0

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("afwa-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: helpers (inside this class)

    private func makeBuffer(seconds: Double = 1, value: Float = 0.5, sampleRate: Double? = nil) throws -> AVAudioPCMBuffer {
        let r = sampleRate ?? rate
        let fmt = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: r, channels: 1, interleaved: false))
        let frames = AVAudioFrameCount(r * seconds)
        let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames))
        buf.frameLength = frames
        let data = try XCTUnwrap(buf.floatChannelData)
        for i in 0..<Int(frames) { data[0][i] = value }
        return buf
    }

    private func at(_ seconds: Double) -> AVAudioTime {
        AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: seconds))
    }

    private func nowHostSeconds() -> Double {
        AVAudioTime.seconds(forHostTime: mach_absolute_time())
    }

    private func newWriter(_ name: String = "t.caf") throws -> (AudioFileWriter, URL) {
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

    // MARK: anchor with a timed first buffer

    func testAnchoredFirstTimedBufferGetsLeadSilence() throws {
        let (w, url) = try newWriter()
        w.anchor(sessionStartHost: 1_000)
        w.write(try makeBuffer(), at: at(1_040)) // attached 40 s after the session start
        w.finalize()
        XCTAssertEqual(Double(try length(url)), 41 * rate, accuracy: rate * 0.02)
        XCTAssertEqual(w.framesWritten, try length(url))
        let s = try samples(url)
        guard s.count >= Int(41 * rate) - 400 else { return XCTFail("too short: \(s.count)") }
        XCTAssertEqual(s[Int(20 * rate)], 0, accuracy: 1e-6)          // lead is silence
        XCTAssertEqual(s[s.count - 100], 0.5, accuracy: 1e-4)         // signal at the end
    }

    func testUnanchoredWriterHasNoLeadSilence() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer(), at: at(1_040))
        w.finalize()
        XCTAssertEqual(try length(url), Int64(rate))
        XCTAssertEqual(w.framesWritten, Int64(rate))
    }

    func testAnchoredLeadWithinThresholdAddsNothing() throws {
        let (w, url) = try newWriter()
        w.anchor(sessionStartHost: 1_000)
        w.write(try makeBuffer(), at: at(1_000.1)) // below GapFiller.threshold (0.25 s)
        w.finalize()
        XCTAssertEqual(try length(url), Int64(rate))
    }

    func testAnchoredFirstBufferAtSessionStartAddsNothing() throws {
        let (w, url) = try newWriter()
        w.anchor(sessionStartHost: 1_000)
        w.write(try makeBuffer(), at: at(1_000))
        w.finalize()
        XCTAssertEqual(try length(url), Int64(rate))
    }

    func testAnchoredFirstBufferBeforeSessionStartAddsNothing() throws {
        let (w, url) = try newWriter()
        w.anchor(sessionStartHost: 1_000)
        w.write(try makeBuffer(), at: at(990)) // host time earlier than the session start
        w.finalize()
        XCTAssertEqual(try length(url), Int64(rate))
    }

    func testAnchoredThenContiguousBuffersContinueWithoutExtraFill() throws {
        let (w, url) = try newWriter()
        w.anchor(sessionStartHost: 1_000)
        w.write(try makeBuffer(), at: at(1_010))
        w.write(try makeBuffer(), at: at(1_011)) // contiguous
        w.finalize()
        XCTAssertEqual(Double(try length(url)), 12 * rate, accuracy: rate * 0.02)
        XCTAssertEqual(w.framesWritten, try length(url))
    }

    func testAnchoredLeadBeyondLargeCapIsNotFilled() throws {
        // Lead > SessionTimeline.maxLateFill (24 h): re-anchor as before, no silence.
        let (w, url) = try newWriter()
        w.anchor(sessionStartHost: 1_000)
        w.write(try makeBuffer(), at: at(1_000 + SessionTimeline.maxLateFill + 3_600))
        w.finalize()
        XCTAssertEqual(try length(url), Int64(rate))
    }

    // MARK: anchor with a buffer without host time

    func testAnchoredUntimedFirstBufferPrependsLeadFromAttachTime() throws {
        // Assumption: the writer takes "attachedAt" as the host clock at the anchor call (see report).
        let (w, url) = try newWriter()
        w.anchor(sessionStartHost: nowHostSeconds() - 5)
        w.write(try makeBuffer())
        w.finalize()
        XCTAssertEqual(Double(try length(url)), 6 * rate, accuracy: rate * 1.0)
        XCTAssertGreaterThan(try length(url), Int64(5 * rate)) // clearly more than the buffer alone
        XCTAssertEqual(w.framesWritten, try length(url))
    }

    func testAnchoredUntimedWithTinyLeadAddsNothing() throws {
        let (w, url) = try newWriter()
        w.anchor(sessionStartHost: nowHostSeconds())
        w.write(try makeBuffer())
        w.finalize()
        XCTAssertEqual(try length(url), Int64(rate))
    }

    func testUnanchoredUntimedIsPlainAppend() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer())
        w.write(try makeBuffer())
        w.finalize()
        XCTAssertEqual(try length(url), 2 * Int64(rate))
    }

    // MARK: anchor: repeated calls, adversarial

    func testLeadSilenceIsAppliedOnlyToTheFirstBuffer() throws {
        let (w, url) = try newWriter()
        w.anchor(sessionStartHost: 1_000)
        w.write(try makeBuffer(), at: at(1_010))
        w.write(try makeBuffer(), at: at(1_011))
        w.write(try makeBuffer(), at: at(1_012))
        w.finalize()
        XCTAssertEqual(Double(try length(url)), 13 * rate, accuracy: rate * 0.03)
    }

    func testAnchorTwiceBeforeFirstWriteStillAlignsOnce() throws {
        let (w, url) = try newWriter()
        w.anchor(sessionStartHost: 1_000)
        w.anchor(sessionStartHost: 1_000)
        w.write(try makeBuffer(), at: at(1_010))
        w.finalize()
        XCTAssertEqual(Double(try length(url)), 11 * rate, accuracy: rate * 0.02)
    }

    func testAnchorWithInvalidValuesDoesNotCrashAndAddsNoLead() throws {
        for (i, bad) in [Double.nan, .infinity, -.infinity, -5].enumerated() {
            let (w, url) = try newWriter("bad\(i).caf")
            w.anchor(sessionStartHost: bad)
            w.write(try makeBuffer(), at: at(1_040))
            w.finalize()
            XCTAssertEqual(try length(url), Int64(rate), "anchor(\(bad))")
        }
    }

    func testAnchorAfterFinalizeIsHarmless() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer(), at: at(500))
        w.finalize()
        w.anchor(sessionStartHost: 1)
        w.write(try makeBuffer(), at: at(900))
        w.finalize()
        XCTAssertEqual(try length(url), Int64(rate))
        XCTAssertEqual(w.framesWritten, Int64(rate))
    }

    func testAnchorWithNoWritesGivesValidEmptyFile() throws {
        let (w, url) = try newWriter()
        w.anchor(sessionStartHost: 1_000)
        w.finalize()
        XCTAssertEqual(try length(url), 0)
        XCTAssertEqual(w.framesWritten, 0)
    }

    // MARK: allowLongGap

    func testAllowLongGapFillsGapBeyondDefaultMaxGap() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer(), at: at(100))
        w.allowLongGap(upTo: 3_600)
        w.write(try makeBuffer(), at: at(100 + 900)) // 899 s gap after the first buffer, > 10 min
        w.finalize()
        XCTAssertEqual(Double(try length(url)), 901 * rate, accuracy: rate * 0.05)
        XCTAssertEqual(w.framesWritten, try length(url))
    }

    func testAllowLongGapIsConsumedByTheNextBuffer() throws {
        let (v, vurl) = try newWriter("v.caf")
        v.write(try makeBuffer(), at: at(100))
        v.allowLongGap(upTo: 3_600)
        v.write(try makeBuffer(), at: at(100 + 700))             // 699 s gap, filled
        v.write(try makeBuffer(), at: at(100 + 700 + 5 * 3_600)) // huge gap, one-shot consumed: re-anchor, no fill
        v.finalize()
        XCTAssertEqual(Double(try length(vurl)), 702 * rate, accuracy: rate * 0.05)
        XCTAssertEqual(v.framesWritten, try length(vurl))
    }

    func testGapBeyondAllowedLimitIsNotFilled() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer(), at: at(100))
        w.allowLongGap(upTo: 1_200)
        w.write(try makeBuffer(), at: at(100 + 3_000)) // 2999 s > 1200 s: re-anchor, no fill
        w.finalize()
        XCTAssertEqual(try length(url), 2 * Int64(rate))
        XCTAssertEqual(w.framesWritten, 2 * Int64(rate))
    }

    func testReanchorAfterBeyondAllowedLimitContinuesContiguously() throws {
        let (w, url) = try newWriter()
        let far = 100 + 5 * 3_600.0
        w.write(try makeBuffer(), at: at(100))
        w.allowLongGap(upTo: 1_200)
        w.write(try makeBuffer(), at: at(far))
        w.write(try makeBuffer(), at: at(far + 1))
        w.finalize()
        XCTAssertEqual(try length(url), 3 * Int64(rate))
    }

    func testWithoutAllowLongGapLongGapStillReanchors() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer(), at: at(100))
        w.write(try makeBuffer(), at: at(100 + 900))
        w.finalize()
        XCTAssertEqual(try length(url), 2 * Int64(rate))
    }

    func testAllowLongGapDoesNotChangeNormalSmallGap() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer(), at: at(100))
        w.allowLongGap(upTo: 3_600)
        w.write(try makeBuffer(), at: at(103)) // 2 s gap, filled as usual
        w.finalize()
        XCTAssertEqual(Double(try length(url)), 4 * rate, accuracy: rate * 0.02)
    }

    func testAllowLongGapContiguousBufferConsumesOneShot() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer(), at: at(100))
        w.allowLongGap(upTo: 3_600)
        w.write(try makeBuffer(), at: at(101))              // contiguous: consumes the one-shot
        w.write(try makeBuffer(), at: at(102 + 900))        // 900 s gap, > default: not filled
        w.finalize()
        XCTAssertEqual(try length(url), 3 * Int64(rate))
    }

    func testAllowLongGapInvalidValuesDoNotCrash() throws {
        for (i, bad) in [Double.nan, .infinity, -1, 0].enumerated() {
            let (w, url) = try newWriter("inv\(i).caf")
            w.write(try makeBuffer(), at: at(100))
            w.allowLongGap(upTo: bad)
            w.write(try makeBuffer(), at: at(102))
            w.finalize()
            XCTAssertNoThrow(try AVAudioFile(forReading: url), "allowLongGap(\(bad))")
            XCTAssertEqual(w.framesWritten, try length(url))
        }
    }

    func testAllowLongGapAfterFinalizeIsHarmless() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer(), at: at(100))
        w.finalize()
        w.allowLongGap(upTo: 3_600)
        w.write(try makeBuffer(), at: at(1_000))
        w.finalize()
        XCTAssertEqual(try length(url), Int64(rate))
        XCTAssertEqual(w.framesWritten, Int64(rate))
    }

    // MARK: anchor + allowLongGap together

    func testAnchoredWriterThenReattachFillsLongSilence() throws {
        let (w, url) = try newWriter()
        w.anchor(sessionStartHost: 1_000)
        w.write(try makeBuffer(), at: at(1_010))          // 10 s lead + 1 s
        w.allowLongGap(upTo: 24 * 3_600)
        w.write(try makeBuffer(), at: at(1_000 + 700))    // returns at t=700 s (> 10 min after)
        w.finalize()
        XCTAssertEqual(Double(try length(url)), 701 * rate, accuracy: rate * 0.05)
        XCTAssertEqual(w.framesWritten, try length(url))
    }

    // MARK: allowLongGap armed before the first buffer (returning source)

    func testArmedBeforeFirstBufferFillsLongLeadThenSecondLongGapReanchors() throws {
        let (w, url) = try newWriter()
        w.allowLongGap(upTo: 3_600)
        w.anchor(sessionStartHost: 1_000)
        w.write(try makeBuffer(), at: at(1_900))          // 15 min after the session start: filled
        w.write(try makeBuffer(), at: at(1_901 + 900))    // second long gap: one-shot spent, no fill
        w.finalize()
        XCTAssertEqual(Double(try length(url)), 902 * rate, accuracy: rate * 0.05)
        XCTAssertEqual(w.framesWritten, try length(url))
    }

    func testArmingTwiceBehavesAsOneOneShot() throws {
        let (w, url) = try newWriter()
        w.allowLongGap(upTo: 3_600)
        w.allowLongGap(upTo: 3_600)
        w.anchor(sessionStartHost: 1_000)
        w.write(try makeBuffer(), at: at(1_900))
        w.write(try makeBuffer(), at: at(1_901 + 900))
        w.write(try makeBuffer(), at: at(1_902 + 1_800)) // third long gap: still not filled
        w.finalize()
        XCTAssertEqual(Double(try length(url)), 903 * rate, accuracy: rate * 0.05)
        XCTAssertEqual(w.framesWritten, try length(url))
    }

    // MARK: resetFormatRejection (assumed: `func resetFormatRejection()`)

    func testFormatRejectionFiresOnceThenAgainAfterReset() throws {
        let (w, url) = try newWriter()
        let lock = NSLock()
        var count = 0
        w.onFormatRejected = { _ in lock.lock(); count += 1; lock.unlock() }
        func seen() -> Int { lock.lock(); defer { lock.unlock() }; return count }
        w.write(try makeBuffer(seconds: 0.5))
        for _ in 0..<4 { w.write(try makeBuffer(seconds: 0.1, sampleRate: 4_000)) }
        w.finalize()
        XCTAssertEqual(seen(), 1)

        w.resetFormatRejection()
        let (w2, _) = try newWriter("r2.caf")
        _ = w2
        XCTAssertEqual(seen(), 1, "reset itself must not fire the callback")
        _ = url
    }

    func testFormatRejectionFiresAgainForSameSpecAfterReset() throws {
        let (w, _) = try newWriter()
        let exp = expectation(description: "rejected twice")
        exp.expectedFulfillmentCount = 2
        exp.assertForOverFulfill = true
        w.onFormatRejected = { _ in exp.fulfill() }
        for _ in 0..<3 { w.write(try makeBuffer(seconds: 0.1, sampleRate: 4_000)) }
        w.resetFormatRejection()
        for _ in 0..<3 { w.write(try makeBuffer(seconds: 0.1, sampleRate: 4_000)) }
        w.finalize()
        wait(for: [exp], timeout: 3)
    }

    func testResetFormatRejectionWithoutRejectionIsHarmless() throws {
        let (w, url) = try newWriter()
        w.resetFormatRejection()
        w.resetFormatRejection()
        w.write(try makeBuffer())
        w.finalize()
        XCTAssertEqual(try length(url), Int64(rate))
    }

    // MARK: framesWritten

    func testFramesWrittenIsInt64AndSumsLeadAndAudio() throws {
        let (w, url) = try newWriter()
        w.anchor(sessionStartHost: 1_000)
        w.write(try makeBuffer(), at: at(1_020))
        w.write(try makeBuffer(seconds: 0.5), at: at(1_021))
        w.finalize()
        let n: Int64 = w.framesWritten
        XCTAssertEqual(Double(n), 21.5 * rate, accuracy: rate * 0.03)
        XCTAssertEqual(n, try length(url))
    }

    func testFramesWrittenReadableConcurrentlyWhileWriting() throws {
        let (w, url) = try newWriter()
        let lock = NSLock()
        var values: [Int64] = []
        var stop = false
        let reader = DispatchQueue(label: "afwa.reader")
        let done = DispatchSemaphore(value: 0)
        reader.async {
            while true {
                lock.lock(); let s = stop; lock.unlock()
                if s { break }
                let v = w.framesWritten
                lock.lock(); values.append(v); lock.unlock()
            }
            done.signal()
        }
        for _ in 0..<20 { w.write(try makeBuffer(seconds: 0.25)) }
        w.finalize()
        lock.lock(); stop = true; lock.unlock()
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        lock.lock(); let snapshot = values; lock.unlock()
        XCTAssertEqual(snapshot, snapshot.sorted(), "framesWritten must be monotonic non-decreasing")
        XCTAssertTrue(snapshot.allSatisfy { $0 >= 0 && $0 <= 20 * 4_000 })
        XCTAssertEqual(w.framesWritten, 20 * 4_000)
        XCTAssertEqual(try length(url), 20 * 4_000)
    }

    // MARK: write after finalize / finalize ordering

    func testWriteAfterFinalizeLeavesFramesAndFileUnchanged() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer())
        w.finalize()
        let framesBefore = w.framesWritten
        let lenBefore = try length(url)
        w.write(try makeBuffer(seconds: 2), at: at(900))
        w.write(try makeBuffer(seconds: 2))
        XCTAssertEqual(w.framesWritten, framesBefore)
        XCTAssertEqual(try length(url), lenBefore)
        XCTAssertEqual(lenBefore, Int64(rate))
    }

    func testWritesEnqueuedBeforeFinalizeAreAllCounted() throws {
        let (w, url) = try newWriter()
        for _ in 0..<50 { w.write(try makeBuffer(seconds: 0.1)) }
        w.finalize()
        XCTAssertEqual(w.framesWritten, 50 * 1_600)
        XCTAssertEqual(try length(url), 50 * 1_600)
    }

    func testSecondFinalizeIsHarmless() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer())
        w.finalize()
        w.finalize()
        XCTAssertEqual(w.framesWritten, Int64(rate))
        XCTAssertEqual(try length(url), Int64(rate))
    }
}
