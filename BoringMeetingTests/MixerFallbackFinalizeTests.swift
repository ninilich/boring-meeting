import XCTest
import AVFoundation
@testable import BoringMeeting

/// Mixer, stop fallback, writer finalization and notification policy.
final class MixerFallbackFinalizeTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("mff-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    /// Writes a CAF with `seconds` of a constant-amplitude tone. 0 seconds -> header-only file.
    private func makeFile(_ name: String, rate: Double, channels: UInt32, seconds: Double, value: Float = 0.5) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: true,
            AVLinearPCMIsBigEndianKey: false,
        ]
        var file: AVAudioFile? = try AVAudioFile(forWriting: url, settings: settings,
                                                 commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = AVAudioFrameCount(seconds * rate)
        if frames > 0, let f = file {
            let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: frames))
            buf.frameLength = frames
            let data = try XCTUnwrap(buf.floatChannelData)
            for c in 0..<Int(channels) { for i in 0..<Int(frames) { data[c][i] = value } }
            try f.write(from: buf)
        }
        file = nil
        return url
    }

    private func mixed(mic: URL, system: URL) async throws -> (frames: Int64, rate: Double, url: URL) {
        let out = dir.appendingPathComponent("mixed-\(UUID().uuidString).caf")
        try await AudioMixer.mix(micURL: mic, systemURL: system, outputURL: out)
        let f = try AVAudioFile(forReading: out)
        return (f.length, f.processingFormat.sampleRate, out)
    }

    private func assertSeconds(_ r: (frames: Int64, rate: Double, url: URL), _ expected: Double,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(Double(r.frames) / r.rate, expected, accuracy: 0.05, file: file, line: line)
    }

    /// Peak absolute sample within [from, to) seconds of the file (channel 0). Returns nil on read problems.
    private func peak(_ url: URL, from: Double, to: Double) -> Float? {
        guard let f = try? AVAudioFile(forReading: url) else { return nil }
        let rate = f.processingFormat.sampleRate
        let start = AVAudioFramePosition(from * rate)
        let count = AVAudioFrameCount(max(0, (to - from) * rate))
        guard count > 0, start >= 0, start < f.length else { return nil }
        f.framePosition = start
        guard let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: count) else { return nil }
        guard (try? f.read(into: buf, frameCount: count)) != nil, buf.frameLength > 0,
              let data = buf.floatChannelData else { return nil }
        var p: Float = 0
        for i in 0..<Int(buf.frameLength) { p = max(p, abs(data[0][i])) }
        return p
    }

    // MARK: mixer basics

    func testMicShorterThanSystemMixIsSystemLength() async throws {
        let m = try makeFile("mic.caf", rate: 16_000, channels: 1, seconds: 2)
        let s = try makeFile("system.caf", rate: 48_000, channels: 2, seconds: 5)
        let r = try await mixed(mic: m, system: s)
        assertSeconds(r, 5)
    }

    func testSystemShorterThanMicMixIsMicLengthWithSilentSystemTail() async throws {
        let m = try makeFile("mic.caf", rate: 48_000, channels: 1, seconds: 5, value: 0.4)
        let s = try makeFile("system.caf", rate: 48_000, channels: 2, seconds: 2, value: 0.4)
        let r = try await mixed(mic: m, system: s)
        assertSeconds(r, 5)
        // Tail comes from the mic only, so it is not silent; the head has both.
        let tail = try XCTUnwrap(peak(r.url, from: 3, to: 4.5))
        let head = try XCTUnwrap(peak(r.url, from: 0.5, to: 1.5))
        XCTAssertGreaterThan(tail, 0.01)
        XCTAssertGreaterThan(head, tail)
    }

    func testMicShorterTailComesFromSystemOnly() async throws {
        let m = try makeFile("mic.caf", rate: 48_000, channels: 1, seconds: 1, value: 0.4)
        let s = try makeFile("system.caf", rate: 48_000, channels: 2, seconds: 4, value: 0.4)
        let r = try await mixed(mic: m, system: s)
        assertSeconds(r, 4)
        let tail = try XCTUnwrap(peak(r.url, from: 2, to: 3.5))
        XCTAssertGreaterThan(tail, 0.01)
    }

    func testNoOneTwentyPercentClamp() async throws {
        let m = try makeFile("mic.caf", rate: 48_000, channels: 1, seconds: 1)
        let s = try makeFile("system.caf", rate: 48_000, channels: 2, seconds: 60)
        let r = try await mixed(mic: m, system: s)
        assertSeconds(r, 60)
    }

    func testEqualLengthsUnchanged() async throws {
        let m = try makeFile("mic.caf", rate: 48_000, channels: 1, seconds: 3)
        let s = try makeFile("system.caf", rate: 48_000, channels: 2, seconds: 3)
        let r = try await mixed(mic: m, system: s)
        assertSeconds(r, 3)
    }

    func testMixTwiceGivesSameLength() async throws {
        let m = try makeFile("mic.caf", rate: 16_000, channels: 1, seconds: 1)
        let s = try makeFile("system.caf", rate: 48_000, channels: 2, seconds: 3)
        let a = try await mixed(mic: m, system: s)
        let b = try await mixed(mic: m, system: s)
        XCTAssertEqual(a.frames, b.frames)
    }

    // MARK: mixer errors

    func testHeaderOnlyMicWithSystemMixesSystemLengthOrThrows() async throws {
        let m = try makeFile("mic.caf", rate: 48_000, channels: 1, seconds: 0)
        let s = try makeFile("system.caf", rate: 48_000, channels: 2, seconds: 3)
        let out = dir.appendingPathComponent("mixed-h.caf")
        do {
            try await AudioMixer.mix(micURL: m, systemURL: s, outputURL: out)
            let f = try AVAudioFile(forReading: out)
            XCTAssertEqual(Double(f.length) / f.processingFormat.sampleRate, 3, accuracy: 0.05)
        } catch {
            // Throwing is acceptable only if StopFallback then picks system-only.
            XCTAssertEqual(StopFallback.decide(mixSucceeded: false, micBytes: 4096,
                                               systemBytes: 1_000_000), .useSystemOnly)
        }
    }

    func testBothHeaderOnlyDoesNotCrash() async throws {
        let m = try makeFile("mic.caf", rate: 48_000, channels: 1, seconds: 0)
        let s = try makeFile("system.caf", rate: 48_000, channels: 2, seconds: 0)
        let out = dir.appendingPathComponent("mixed-0.caf")
        do { try await AudioMixer.mix(micURL: m, systemURL: s, outputURL: out) } catch {}
    }

    func testMissingInputThrows() async throws {
        let s = try makeFile("system.caf", rate: 48_000, channels: 2, seconds: 1)
        let out = dir.appendingPathComponent("mixed-m.caf")
        do {
            try await AudioMixer.mix(micURL: dir.appendingPathComponent("nope.caf"), systemURL: s, outputURL: out)
            XCTFail("expected throw")
        } catch {}
    }

    // MARK: stop fallback

    func testSystemOnlyFallbackMatrix() {
        let t = StopFallback.minUsableBytes
        XCTAssertEqual(StopFallback.decide(mixSucceeded: false, micBytes: 4096, systemBytes: t), .useSystemOnly)
        XCTAssertEqual(StopFallback.decide(mixSucceeded: false, micBytes: t - 1, systemBytes: 10_000_000), .useSystemOnly)
        XCTAssertEqual(StopFallback.decide(mixSucceeded: false, micBytes: 0, systemBytes: t - 1), .fail)
        XCTAssertEqual(StopFallback.decide(mixSucceeded: false, micBytes: 0, systemBytes: 0), .fail)
        XCTAssertEqual(StopFallback.decide(mixSucceeded: false, micBytes: 0), .fail)
        XCTAssertEqual(StopFallback.decide(mixSucceeded: false, micBytes: -1, systemBytes: -1), .fail)
        // Mic usable still wins; a successful mix ignores sizes.
        XCTAssertEqual(StopFallback.decide(mixSucceeded: false, micBytes: t, systemBytes: t), .useMicOnly)
        XCTAssertEqual(StopFallback.decide(mixSucceeded: true, micBytes: 0, systemBytes: 0), .useNormalFile)
    }

    // MARK: finalizeAll

    private struct Boom: Error {}
    private final class Fake: WriterFinalizing {
        let fails: Bool
        private(set) var calls = 0
        init(fails: Bool) { self.fails = fails }
        func finalize() throws { calls += 1; if fails { throw Boom() } }
    }

    func testFinalizeAllRunsBothEvenIfFirstThrows() {
        let a = Fake(fails: true), b = Fake(fails: false)
        WriterFinalizer.finalizeAll([a, b])
        XCTAssertEqual([a.calls, b.calls], [1, 1])
    }

    func testFinalizeAllRunsBothEvenIfSecondThrows() {
        let a = Fake(fails: false), b = Fake(fails: true)
        WriterFinalizer.finalizeAll([a, b])
        XCTAssertEqual([a.calls, b.calls], [1, 1])
    }

    func testFinalizeAllBothFailAndNilAndEmpty() {
        let a = Fake(fails: true), b = Fake(fails: true)
        WriterFinalizer.finalizeAll([a, b])
        XCTAssertEqual([a.calls, b.calls], [1, 1])
        let c = Fake(fails: false)
        WriterFinalizer.finalizeAll([nil, c])
        XCTAssertEqual(c.calls, 1)
        WriterFinalizer.finalizeAll([])
        WriterFinalizer.finalizeAll([nil, nil])
    }

    // MARK: notification

    func testWriteErrorNotifiesOnlyWhenNotWatching() {
        let r = StopReason.writeError
        XCTAssertTrue(ForcedStopNotificationPolicy.shouldNotify(reason: r, appIsActive: false, mainWindowVisible: true))
        XCTAssertTrue(ForcedStopNotificationPolicy.shouldNotify(reason: r, appIsActive: true, mainWindowVisible: false))
        XCTAssertTrue(ForcedStopNotificationPolicy.shouldNotify(reason: r, appIsActive: false, mainWindowVisible: false))
        XCTAssertFalse(ForcedStopNotificationPolicy.shouldNotify(reason: r, appIsActive: true, mainWindowVisible: true))
    }

    func testNotificationContentIsOnlyTheStopMessage() {
        let loss = SourceLoss(sources: [.microphone], atElapsed: 754)
        let c = ForcedStopNotificationPolicy.content(for: .sourcesLost(loss), saved: true)
        XCTAssertEqual(c.title, "Recording stopped")
        XCTAssertEqual(c.body, SourceLossPolicy.stopMessage(for: loss, saved: true))
        let s = ForcedStopNotificationPolicy.content(for: .systemSleep(atElapsed: 754), saved: true)
        XCTAssertEqual(s.title, "Recording stopped")
        XCTAssertEqual(s.body, SourceLossPolicy.sleepStopMessage(atElapsed: 754, saved: true))
        for body in [c.body, s.body] {
            XCTAssertTrue(body.hasPrefix("Recording stopped: "), body)
            XCTAssertFalse(body.contains("/"), body)
            XCTAssertFalse(body.contains(".caf"), body)
        }
        let w = ForcedStopNotificationPolicy.content(for: .writeError, saved: true)
        XCTAssertEqual(w.title, "Recording stopped")
        XCTAssertFalse(w.body.isEmpty)
        XCTAssertFalse(w.body.contains("/"))
    }

    func testNotificationContentPassesSavedFlagThrough() {
        let loss = SourceLoss(sources: [.systemAudio], atElapsed: 61)
        let c = ForcedStopNotificationPolicy.content(for: .sourcesLost(loss), saved: false)
        XCTAssertEqual(c.title, "Recording stopped")
        XCTAssertEqual(c.body, SourceLossPolicy.stopMessage(for: loss, saved: false))
        XCTAssertTrue(c.body.contains(SourceLossPolicy.notSavedSentence), c.body)
        XCTAssertFalse(c.body.contains("/"), c.body)
        let s = ForcedStopNotificationPolicy.content(for: .systemSleep(atElapsed: 61), saved: false)
        XCTAssertEqual(s.body, SourceLossPolicy.sleepStopMessage(atElapsed: 61, saved: false))
        let w = ForcedStopNotificationPolicy.content(for: .writeError, saved: false)
        XCTAssertEqual(w.body, ForcedStopNotificationPolicy.content(for: .writeError, saved: true).body)
    }
}
