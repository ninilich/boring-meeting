import Foundation
import FluidAudio

struct ParakeetSegment: Equatable {
    let text: String
    let start: Double
    let end: Double
}

actor ParakeetTranscriber {
    static let modelVersion: AsrModelVersion = .ultra
    static let huggingFaceRepo = "FluidInference/parakeet-ultra-coreml"
    static let folderName = "parakeet-ultra"

    private let manager: AsrManager

    private init(manager: AsrManager) {
        self.manager = manager
    }

    static func modelsExist(at folder: URL) -> Bool {
        AsrModels.modelsExist(at: folder, version: modelVersion)
    }

    static func download(to folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        _ = try await AsrModels.download(to: folder, version: modelVersion) { progress($0.fractionCompleted) }
    }

    static func load(from folder: URL) async throws -> ParakeetTranscriber {
        let models = try await AsrModels.load(from: folder, version: modelVersion)
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        return ParakeetTranscriber(manager: manager)
    }

    func transcribe(
        path: String,
        language: String?,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> [ParakeetSegment] {
        let stream = await manager.transcriptionProgressStream
        let progressTask = Task {
            for try await value in stream { progress(value) }
        }
        defer { progressTask.cancel() }

        var state = TdtDecoderState.make()
        let result = try await manager.transcribe(
            URL(fileURLWithPath: path),
            decoderState: &state,
            language: language.flatMap(Language.init(rawValue:))
        )
        try Task.checkCancellation()
        return Self.segments(from: buildWordTimings(from: result.tokenTimings ?? []))
    }

    /// Splits words into segments at sentence ends and pauses.
    static func segments(from words: [WordTiming], pause: Double = 1.0) -> [ParakeetSegment] {
        var segments: [ParakeetSegment] = []
        var current: [WordTiming] = []

        func flush() {
            guard let first = current.first, let last = current.last else { return }
            let text = current.map(\.word).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            if !text.isEmpty {
                segments.append(ParakeetSegment(text: text, start: first.startTime, end: last.endTime))
            }
            current = []
        }

        for word in words {
            if let last = current.last, word.startTime - last.endTime >= pause {
                flush()
            }
            current.append(word)
            if let char = word.word.last, ".?!…".contains(char) {
                flush()
            }
        }
        flush()
        return segments
    }
}
