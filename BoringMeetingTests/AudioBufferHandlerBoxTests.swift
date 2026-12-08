import XCTest
import AVFoundation
@testable import BoringMeeting

/// `AudioBufferHandlerBox`: optional `AudioBufferHandler` stored under a lock (`var handler: AudioBufferHandler?`).
final class AudioBufferHandlerBoxTests: XCTestCase {

    private func makeBuffer() throws -> AVAudioPCMBuffer {
        let fmt = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false))
        let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 160))
        buf.frameLength = 160
        return buf
    }

    private func makeTime() -> AVAudioTime {
        AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: 1))
    }

    func testInitiallyNil() {
        XCTAssertNil(AudioBufferHandlerBox().handler)
    }

    func testSetThenGetReturnsCallableClosure() throws {
        let box = AudioBufferHandlerBox()
        var calls = 0
        box.handler = { _, _ in calls += 1 }
        let h = try XCTUnwrap(box.handler)
        h(try makeBuffer(), makeTime())
        h(try makeBuffer(), makeTime())
        XCTAssertEqual(calls, 2)
    }

    func testSettingNilClears() {
        let box = AudioBufferHandlerBox()
        box.handler = { _, _ in }
        box.handler = nil
        XCTAssertNil(box.handler)
    }

    func testReplacingUsesNewClosure() throws {
        let box = AudioBufferHandlerBox()
        var a = 0, b = 0
        box.handler = { _, _ in a += 1 }
        box.handler = { _, _ in b += 1 }
        try XCTUnwrap(box.handler)(try makeBuffer(), makeTime())
        XCTAssertEqual(a, 0)
        XCTAssertEqual(b, 1)
    }

    func testCopiedClosureStillWorksAfterClear() throws {
        let box = AudioBufferHandlerBox()
        var calls = 0
        box.handler = { _, _ in calls += 1 }
        let h = try XCTUnwrap(box.handler)
        box.handler = nil
        h(try makeBuffer(), makeTime())
        XCTAssertEqual(calls, 1)
        XCTAssertNil(box.handler)
    }

    func testConcurrentSetClearAndCallSmoke() throws {
        let box = AudioBufferHandlerBox()
        let lock = NSLock()
        var counter = 0
        let buf = try makeBuffer()
        let time = makeTime()
        let handler: AudioBufferHandler = { _, _ in lock.lock(); counter += 1; lock.unlock() }
        DispatchQueue.concurrentPerform(iterations: 2_000) { i in
            switch i % 3 {
            case 0: box.handler = handler
            case 1: box.handler = nil
            default: box.handler?(buf, time)
            }
        }
        lock.lock(); let c = counter; lock.unlock()
        XCTAssertGreaterThanOrEqual(c, 0)
        XCTAssertLessThanOrEqual(c, 667)
    }
}
