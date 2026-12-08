import XCTest
import AVFoundation
@testable import BoringMeeting

/// AudioFileWriter converts to the fixed file format. Synthetic buffers, temp dir.
/// Assumed API (writer API): `AudioFileWriter(url:sampleRate:channels:)` throws,
/// `write(_:at:)`, `finalize()` drains the writer queue, `onFormatRejected`.
final class AudioWriterMixerTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("awm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeBuffer(rate: Double, channels: UInt32, frames: AVAudioFrameCount, value: Float = 0.25) throws -> AVAudioPCMBuffer {
        let fmt: AVAudioFormat
        if channels <= 2 {
            fmt = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: channels, interleaved: false))
        } else {
            let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels))
            fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: layout)
        }
        let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames))
        buf.frameLength = frames
        let data = try XCTUnwrap(buf.floatChannelData)
        for c in 0..<Int(channels) {
            for i in 0..<Int(frames) { data[c][i] = value * sinf(Float(i) * 0.05) }
        }
        return buf
    }

    private func frameCount(_ url: URL) throws -> (frames: Int64, rate: Double, channels: UInt32) {
        let f = try AVAudioFile(forReading: url)
        return (f.length, f.processingFormat.sampleRate, f.processingFormat.channelCount)
    }

    private func newWriter(_ name: String = "mic.caf", rate: Double = 48_000, channels: UInt32 = 1) throws -> (AudioFileWriter, URL) {
        let url = dir.appendingPathComponent(name)
        let w = try AudioFileWriter(url: url, sampleRate: rate, channels: channels)
        try w.start()
        return (w, url)
    }

    // W2: equal formats pass through byte-for-frame identically.
    func testEqualFormatFrameCountExact() throws {
        let (w, url) = try newWriter()
        for _ in 0..<10 { w.write(try makeBuffer(rate: 48_000, channels: 1, frames: 4800)) }
        w.finalize()
        let r = try frameCount(url)
        XCTAssertEqual(r.frames, 48_000)
        XCTAssertEqual(r.rate, 48_000)
        XCTAssertEqual(r.channels, 1)
    }

    func testEqualFormatSamplesUnchanged() throws {
        let (w, url) = try newWriter()
        let b = try makeBuffer(rate: 48_000, channels: 1, frames: 1000)
        w.write(b)
        w.finalize()
        let f = try AVAudioFile(forReading: url)
        let out = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 1000))
        try f.read(into: out)
        XCTAssertEqual(out.frameLength, 1000)
        for i in stride(from: 0, to: 1000, by: 97) {
            XCTAssertEqual(try XCTUnwrap(out.floatChannelData)[0][i], try XCTUnwrap(b.floatChannelData)[0][i], accuracy: 1e-3)
        }
    }

    // A different rate is converted to the file rate (about 1 s).
    func testConvertsFrom16kMono() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer(rate: 16_000, channels: 1, frames: 16_000))
        w.finalize()
        let r = try frameCount(url)
        // SRC priming/flush may differ by a few dozen frames; 64 is about 1.3 ms.
        XCTAssertEqual(Double(r.frames), 48_000, accuracy: 64)
        XCTAssertEqual(r.rate, 48_000)
        XCTAssertEqual(r.channels, 1)
    }

    func testConvertsFrom44kStereoToMonoFile() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer(rate: 44_100, channels: 2, frames: 44_100))
        w.finalize()
        let r = try frameCount(url)
        XCTAssertEqual(Double(r.frames), 48_000, accuracy: 64)
        XCTAssertEqual(r.channels, 1)
    }

    func testConvertsThreeChannelsToStereoFile() throws {
        let (w, url) = try newWriter(channels: 2)
        w.write(try makeBuffer(rate: 48_000, channels: 3, frames: 48_000))
        w.finalize()
        let r = try frameCount(url)
        XCTAssertEqual(r.frames, 48_000) // same rate, channel map only: exact
        XCTAssertEqual(r.channels, 2)
    }

    // Format change mid-recording: no abort, file format stays fixed, total about the sum.
    func testFormatChangeMidRecordingDoesNotAbort() throws {
        let (w, url) = try newWriter()
        var rejected = 0
        w.onFormatRejected = { _ in rejected += 1 }
        w.write(try makeBuffer(rate: 48_000, channels: 1, frames: 48_000))
        w.write(try makeBuffer(rate: 16_000, channels: 1, frames: 16_000))
        w.write(try makeBuffer(rate: 44_100, channels: 2, frames: 44_100))
        w.write(try makeBuffer(rate: 48_000, channels: 1, frames: 48_000))
        w.finalize()
        let r = try frameCount(url)
        XCTAssertEqual(Double(r.frames), 192_000, accuracy: 2_048) // one converter block (~2k frames) in total across the two converted segments
        XCTAssertEqual(r.rate, 48_000)
        XCTAssertEqual(r.channels, 1)
        XCTAssertEqual(rejected, 0)
    }

    // Many small converted buffers: long-lived converter must not lose or add much.
    func testManySmallConvertedBuffersKeepTotalLength() throws {
        let (w, url) = try newWriter()
        for _ in 0..<50 { w.write(try makeBuffer(rate: 16_000, channels: 1, frames: 1_600)) } // 5 s
        w.finalize()
        let r = try frameCount(url)
        XCTAssertEqual(Double(r.frames), 240_000, accuracy: 2_048) // one converter block (~2k frames); per-buffer loss must not accumulate over 50 buffers
    }

    // Multichannel start: channels capped at 2.
    func testInitWithFourChannelsCreatesStereoFile() throws {
        let (w, url) = try newWriter(channels: 4)
        w.write(try makeBuffer(rate: 48_000, channels: 4, frames: 4_800))
        w.finalize()
        let r = try frameCount(url)
        XCTAssertEqual(r.channels, 2)
        XCTAssertEqual(r.frames, 4_800)
    }

    // Adversarial: unsupported incoming rate is rejected once, not written, not crashing.
    func testRejectedFormatReportedOnceAndNotWritten() throws {
        let (w, url) = try newWriter()
        let exp = expectation(description: "rejected")
        exp.assertForOverFulfill = true
        var seen: [AudioFormatSpec] = []
        w.onFormatRejected = { spec in seen.append(spec); exp.fulfill() }
        w.write(try makeBuffer(rate: 48_000, channels: 1, frames: 4_800))
        for _ in 0..<5 { w.write(try makeBuffer(rate: 4_000, channels: 1, frames: 400)) }
        w.finalize()
        wait(for: [exp], timeout: 2)
        XCTAssertEqual(seen.count, 1)
        XCTAssertEqual(seen.first?.sampleRate, 4_000)
        XCTAssertEqual(try frameCount(url).frames, 4_800)
    }

    // Empty input.
    func testZeroLengthBufferAndNoWritesGiveValidFile() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer(rate: 16_000, channels: 1, frames: 0))
        w.finalize()
        XCTAssertEqual(try frameCount(url).frames, 0)
    }

    // Idempotency / late writes.
    func testFinalizeTwiceAndWriteAfterFinalizeAreHarmless() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer(rate: 48_000, channels: 1, frames: 4_800))
        w.finalize()
        w.finalize()
        w.write(try makeBuffer(rate: 48_000, channels: 1, frames: 4_800))
        w.write(try makeBuffer(rate: 16_000, channels: 1, frames: 1_600))
        XCTAssertEqual(try frameCount(url).frames, 4_800)
    }

    // Cancellation: concurrent writes racing finalize must not crash and must leave a readable file.
    func testConcurrentWritesRacingFinalize() throws {
        let (w, url) = try newWriter()
        let group = DispatchGroup()
        for i in 0..<20 {
            group.enter()
            DispatchQueue.global().async {
                if let b = try? self.makeBuffer(rate: i % 2 == 0 ? 16_000 : 48_000, channels: 1, frames: 1_600) { w.write(b) }
                group.leave()
            }
        }
        w.finalize()
        group.wait()
        w.finalize()
        XCTAssertNoThrow(try AVAudioFile(forReading: url))
    }

    // MARK: ramp continuity across 4096-frame converter slices

    /// 4-channel buffer: ch0 = (start + i) / 16384, ch1 = -ch0, ch2/ch3 = 0.5 (must not leak into the stereo file).
    private func rampBuffer(frames: Int, start: Int) throws -> AVAudioPCMBuffer {
        let buf = try makeBuffer(rate: 48_000, channels: 4, frames: AVAudioFrameCount(frames))
        let d = try XCTUnwrap(buf.floatChannelData)
        for i in 0..<frames {
            let v = Float(start + i) / 16_384
            d[0][i] = v; d[1][i] = -v; d[2][i] = 0.5; d[3][i] = 0.5
        }
        return buf
    }

    private func readAll(_ url: URL, total: Int) throws -> AVAudioPCMBuffer {
        let f = try AVAudioFile(forReading: url)
        let out = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(total + 1000)))
        try f.read(into: out)
        return out
    }

    private func assertRamp(_ out: AVAudioPCMBuffer, total: Int, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(Int(out.frameLength), total, file: file, line: line)
        let d = try XCTUnwrap(out.floatChannelData)
        // 16-bit quantisation error is ~1.5e-5; ramp step is 6.1e-5, so 2.5e-5 catches a one-sample shift.
        for i in 0..<min(total, Int(out.frameLength)) {
            XCTAssertEqual(d[0][i], Float(i) / 16_384, accuracy: 2.5e-5, "ch0 frame \(i)", file: file, line: line)
            XCTAssertEqual(d[1][i], -Float(i) / 16_384, accuracy: 2.5e-5, "ch1 frame \(i)", file: file, line: line)
            if i == 4_094 || i == 8_190 { // stop flooding after a boundary failure
                continue
            }
        }
    }

    func testLongBufferFourChannelsToStereoKeepsEverySample() throws {
        let (w, url) = try newWriter(channels: 2)
        w.write(try rampBuffer(frames: 10_000, start: 0))
        w.finalize()
        let r = try frameCount(url)
        XCTAssertEqual(r.frames, 10_000)
        XCTAssertEqual(r.channels, 2)
        try assertRamp(try readAll(url, total: 10_000), total: 10_000)
    }

    func testTwoConsecutiveLongBuffersFourChannelsToStereoKeepEverySample() throws {
        let (w, url) = try newWriter(channels: 2)
        w.write(try rampBuffer(frames: 5_000, start: 0))      // tail 904 frames past one slice
        w.write(try rampBuffer(frames: 5_000, start: 5_000))
        w.finalize()
        XCTAssertEqual(try frameCount(url).frames, 10_000)
        try assertRamp(try readAll(url, total: 10_000), total: 10_000)
    }

    // MARK: framesWritten (assumed: `var framesWritten: Int64 { get }`, valid after finalize() drains the queue)

    private func hostTime(_ seconds: Double) -> AVAudioTime {
        AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: seconds))
    }

    func testFramesWrittenIsZeroForFreshWriter() throws {
        let (w, _) = try newWriter()
        XCTAssertEqual(w.framesWritten, 0)
        w.finalize()
        XCTAssertEqual(w.framesWritten, 0)
    }

    func testFramesWrittenCountsWrittenFrames() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer(rate: 48_000, channels: 1, frames: 4_800))
        w.finalize()
        XCTAssertEqual(w.framesWritten, 4_800)
        XCTAssertEqual(w.framesWritten, try frameCount(url).frames)
    }

    func testFramesWrittenAccumulatesAcrossBuffers() throws {
        let (w, url) = try newWriter()
        w.write(try makeBuffer(rate: 48_000, channels: 1, frames: 4_800))
        w.write(try makeBuffer(rate: 48_000, channels: 1, frames: 1_200))
        w.finalize()
        XCTAssertEqual(w.framesWritten, 6_000)
        XCTAssertEqual(w.framesWritten, try frameCount(url).frames)
    }

    func testFramesWrittenIncludesGapSilenceFrames() throws {
        let (w, url) = try newWriter()
        let t0 = 2_000.0
        w.write(try makeBuffer(rate: 48_000, channels: 1, frames: 48_000), at: hostTime(t0))
        w.write(try makeBuffer(rate: 48_000, channels: 1, frames: 48_000), at: hostTime(t0 + 3)) // 2 s gap
        w.finalize()
        XCTAssertEqual(Double(w.framesWritten), 4 * 48_000, accuracy: 480)
        XCTAssertEqual(w.framesWritten, try frameCount(url).frames)
    }

    func testFramesWrittenStableAfterRepeatedFinalizeAndLateWrite() throws {
        let (w, _) = try newWriter()
        w.write(try makeBuffer(rate: 48_000, channels: 1, frames: 4_800))
        w.finalize()
        w.finalize()
        w.write(try makeBuffer(rate: 48_000, channels: 1, frames: 4_800))
        XCTAssertEqual(w.framesWritten, 4_800)
    }

    func testBufferSizesAroundSliceBoundaryExact() throws {
        for n in [4_095, 4_096, 4_097, 8_192, 8_193] {
            let (w, url) = try newWriter("b\(n).caf", channels: 2)
            w.write(try rampBuffer(frames: n, start: 0))
            w.finalize()
            XCTAssertEqual(try frameCount(url).frames, Int64(n), "frames \(n)")
        }
    }
}
