import XCTest
import AVFoundation
@testable import BoringMeeting

final class RecordingsFolderScannerTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ScannerTests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    @discardableResult
    private func makeFolder(_ name: String, files: [String: Int] = [:], modified: Date? = nil) throws -> URL {
        let dir = root.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for (n, size) in files {
            let f = dir.appendingPathComponent(n)
            try Data(repeating: 0x41, count: size).write(to: f)
            if let modified { try fm.setAttributes([.modificationDate: modified], ofItemAtPath: f.path) }
        }
        if let modified { try fm.setAttributes([.modificationDate: modified], ofItemAtPath: dir.path) }
        return dir
    }

    private func writeSilentCAF(at url: URL, seconds: Double, sampleRate: Double = 8000) throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
        let frames = AVAudioFrameCount(seconds * sampleRate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        let file = try AVAudioFile(forWriting: url, settings: format.settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
    }

    // MARK: empty root

    func testScanEmptyRootReturnsEmpty() {
        XCTAssertEqual(RecordingsFolderScanner.scan(root: root), [])
        XCTAssertEqual(RecordingsFolderScanner.totalBytes(root: root), 0)
    }

    func testScanMissingRootReturnsEmpty() {
        let missing = root.appendingPathComponent("nope")
        XCTAssertEqual(RecordingsFolderScanner.scan(root: missing), [])
        XCTAssertEqual(RecordingsFolderScanner.totalBytes(root: missing), 0)
    }

    func testScanReturnsOnlyRealRecordingDirectoriesSortedByName() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try makeFolder("recording_b", files: ["mic.caf": 100, "system.caf": 50], modified: date)
        try makeFolder("recording_a", files: ["mic.caf": 10], modified: date)
        try makeFolder("other_folder", files: ["mic.caf": 10])
        try Data(count: 5).write(to: root.appendingPathComponent("recording_file.txt")) // stray file with prefix
        // symlinked folder
        let target = try makeFolder("somewhere_else", files: ["mic.caf": 10])
        try fm.createSymbolicLink(at: root.appendingPathComponent("recording_link"), withDestinationURL: target)

        let result = RecordingsFolderScanner.scan(root: root)
        XCTAssertEqual(result.map(\.name), ["recording_a", "recording_b"])

        let b = try XCTUnwrap(result.last)
        XCTAssertEqual(b.totalBytes, 150)
        XCTAssertEqual(Set(b.files.map(\.name)), ["mic.caf", "system.caf"])
        XCTAssertEqual(b.files.first { $0.name == "mic.caf" }?.bytes, 100)
        XCTAssertEqual(b.files.first { $0.name == "system.caf" }?.bytes, 50)
        XCTAssertEqual(b.newestModification.timeIntervalSince1970, date.timeIntervalSince1970, accuracy: 2)
        XCTAssertEqual(b.url.lastPathComponent, "recording_b")
    }

    func testScanNewestModificationIsNewestFileInside() throws {
        let dir = try makeFolder("recording_x", files: ["mic.caf": 10, "system.caf": 10],
                                 modified: Date(timeIntervalSince1970: 1_600_000_000))
        let newest = Date(timeIntervalSince1970: 1_650_000_000)
        try fm.setAttributes([.modificationDate: newest], ofItemAtPath: dir.appendingPathComponent("system.caf").path)
        let info = try XCTUnwrap(RecordingsFolderScanner.scan(root: root).first)
        XCTAssertEqual(info.newestModification.timeIntervalSince1970, newest.timeIntervalSince1970, accuracy: 2)
    }

    func testScanEmptyRecordingFolder() throws {
        try makeFolder("recording_empty")
        let info = try XCTUnwrap(RecordingsFolderScanner.scan(root: root).first)
        XCTAssertEqual(info.files, [])
        XCTAssertEqual(info.totalBytes, 0)
        XCTAssertNil(info.audioSeconds)
    }

    func testScanIsReadOnlyAndRepeatable() throws {
        try makeFolder("recording_a", files: ["mic.caf": 10])
        let first = RecordingsFolderScanner.scan(root: root)
        let second = RecordingsFolderScanner.scan(root: root)
        XCTAssertEqual(first, second)
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("recording_a/mic.caf").path))
    }

    func testTotalBytesCoversWholeTree() throws {
        try makeFolder("recording_a", files: ["mic.caf": 100])
        try makeFolder("other", files: ["x.bin": 40])
        try Data(count: 7).write(to: root.appendingPathComponent("stray.txt"))
        let nested = root.appendingPathComponent("recording_a/sub", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data(count: 3).write(to: nested.appendingPathComponent("n.bin"))
        XCTAssertEqual(RecordingsFolderScanner.totalBytes(root: root), 150)
    }

    // MARK: audio duration

    func testScanComputesAudioSecondsForValidFile() throws {
        let dir = try makeFolder("recording_audio")
        try writeSilentCAF(at: dir.appendingPathComponent("mic.caf"), seconds: 2)
        let info = try XCTUnwrap(RecordingsFolderScanner.scan(root: root).first)
        XCTAssertEqual(try XCTUnwrap(info.audioSeconds), 2.0, accuracy: 0.05)
    }

    func testScanAudioSecondsIsMaxAcrossFiles() throws {
        let dir = try makeFolder("recording_two")
        try writeSilentCAF(at: dir.appendingPathComponent("mic.caf"), seconds: 1)
        try writeSilentCAF(at: dir.appendingPathComponent("system.caf"), seconds: 3)
        let info = try XCTUnwrap(RecordingsFolderScanner.scan(root: root).first)
        XCTAssertEqual(try XCTUnwrap(info.audioSeconds), 3.0, accuracy: 0.05)
    }

    func testScanAudioSecondsNilForGarbage() throws {
        try makeFolder("recording_garbage", files: ["mic.caf": 2048])
        let info = try XCTUnwrap(RecordingsFolderScanner.scan(root: root).first)
        XCTAssertNil(info.audioSeconds)
        XCTAssertEqual(info.totalBytes, 2048)
    }

    func testScanAudioSecondsNilForNonAudioFilesOnly() throws {
        try makeFolder("recording_text", files: ["notes.txt": 100])
        let info = try XCTUnwrap(RecordingsFolderScanner.scan(root: root).first)
        XCTAssertNil(info.audioSeconds)
    }

    // MARK: hasUnaccountedData

    func testNormalFoldersHaveNoUnaccountedData() throws {
        try makeFolder("recording_empty")
        try makeFolder("recording_hdr", files: ["mic.caf": 100, "system.caf": 100])
        let dir = try makeFolder("recording_ok")
        try writeSilentCAF(at: dir.appendingPathComponent("mixed.caf"), seconds: 1)
        for info in RecordingsFolderScanner.scan(root: root) {
            XCTAssertFalse(info.hasUnaccountedData, info.name)
        }
    }

    func testNestedDirectorySetsFlagAndActionIsTrash() throws {
        let dir = try makeFolder("recording_nested")
        try fm.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        let info = try XCTUnwrap(RecordingsFolderScanner.scan(root: root).first)
        XCTAssertTrue(info.hasUnaccountedData)
        XCTAssertEqual(OrphanPolicy.action(for: info), .keepUnfinished)
    }

    func testSymlinkInsideFolderSetsFlag() throws {
        let dir = try makeFolder("recording_link", files: ["mic.caf": 100])
        let outside = try makeFolder("elsewhere", files: ["x.bin": 10])
        try fm.createSymbolicLink(at: dir.appendingPathComponent("lnk"), withDestinationURL: outside)
        let info = try XCTUnwrap(RecordingsFolderScanner.scan(root: root).first { $0.name == "recording_link" })
        XCTAssertTrue(info.hasUnaccountedData)
        XCTAssertEqual(OrphanPolicy.action(for: info), .keepUnfinished)
    }

    func testShortReadableSystemPlusLargeGarbageMicIsTrash() throws {
        let dir = try makeFolder("recording_mix", files: ["mic.caf": 200_000])
        try writeSilentCAF(at: dir.appendingPathComponent("system.caf"), seconds: 2)
        let info = try XCTUnwrap(RecordingsFolderScanner.scan(root: root).first)
        XCTAssertTrue(info.hasUnaccountedData)
        XCTAssertEqual(OrphanPolicy.action(for: info), .keepUnfinished)
    }

    func testShortReadableMicPlusNotesIsTrash() throws {
        let dir = try makeFolder("recording_notes", files: ["notes.txt": 10])
        try writeSilentCAF(at: dir.appendingPathComponent("mic.caf"), seconds: 1)
        let info = try XCTUnwrap(RecordingsFolderScanner.scan(root: root).first)
        XCTAssertTrue(info.hasUnaccountedData)
        XCTAssertEqual(OrphanPolicy.action(for: info), .keepUnfinished)
    }

    func testForeignAudioExtensionSetsFlag() throws {
        try makeFolder("recording_wav", files: ["foo.wav": 10])
        let info = try XCTUnwrap(RecordingsFolderScanner.scan(root: root).first)
        XCTAssertTrue(info.hasUnaccountedData)
    }

    func testCleanShortAndHeaderOnlyFoldersStillDeleteOutright() throws {
        let dir = try makeFolder("recording_short")
        try writeSilentCAF(at: dir.appendingPathComponent("mic.caf"), seconds: 1)
        try makeFolder("recording_empty")
        try makeFolder("recording_hdr", files: ["mic.caf": 100])
        let infos = RecordingsFolderScanner.scan(root: root)
        XCTAssertEqual(infos.count, 3)
        for info in infos {
            XCTAssertFalse(info.hasUnaccountedData, info.name)
            XCTAssertEqual(OrphanPolicy.action(for: info), .deleteOutright, info.name)
        }
    }

    func testSymlinkNamedRecordingPointingOutsideRootIsNotListed() throws {
        let outsideRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ScannerOutside-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: outsideRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: outsideRoot) }
        try fm.createSymbolicLink(at: root.appendingPathComponent("recording_x"), withDestinationURL: outsideRoot)
        XCTAssertEqual(RecordingsFolderScanner.scan(root: root), [])
    }
}
