import Foundation
import AVFoundation

/// Mixes microphone and system audio files offline after recording
class AudioMixer {
    
    // MARK: - Public Methods
    
    /// Mix microphone and system audio files
    /// - Parameters:
    ///   - micURL: URL to mic.caf file
    ///   - systemURL: URL to system.caf file
    ///   - outputURL: URL for mixed.caf output
    ///   - micGain: Microphone gain (0.0-1.0, default 0.5)
    ///   - systemGain: System audio gain (0.0-1.0, default 0.5)
    static func mix(
        micURL: URL,
        systemURL: URL,
        outputURL: URL,
        micGain: Float = 0.5,
        systemGain: Float = 0.5
    ) async throws {
        // Run on background thread to avoid blocking UI
        try await Task.detached {
            try Self.mixSync(
                micURL: micURL,
                systemURL: systemURL,
                outputURL: outputURL,
                micGain: micGain,
                systemGain: systemGain
            )
        }.value
    }
    
    /// Synchronous mixing implementation (run on background thread)
    private nonisolated static func mixSync(
        micURL: URL,
        systemURL: URL,
        outputURL: URL,
        micGain: Float = 0.5,
        systemGain: Float = 0.5
    ) throws {
        print("🎚️ Mixing audio files...")
        
        // Open input files
        let micFile = try AVAudioFile(forReading: micURL)
        let systemFile = try AVAudioFile(forReading: systemURL)

        let micDurationSeconds = Double(micFile.length) / micFile.fileFormat.sampleRate
        let systemDurationSeconds = Double(systemFile.length) / systemFile.fileFormat.sampleRate

        diagnosticLog("Input files:")
        diagnosticLog("- mic fileFormat: \(describe(format: micFile.fileFormat))")
        diagnosticLog("- mic processingFormat: \(describe(format: micFile.processingFormat))")
        diagnosticLog("- mic length: \(micFile.length) frames, \(String(format: "%.3f", micDurationSeconds))s")
        diagnosticLog("- system fileFormat: \(describe(format: systemFile.fileFormat))")
        diagnosticLog("- system processingFormat: \(describe(format: systemFile.processingFormat))")
        diagnosticLog("- system length: \(systemFile.length) frames, \(String(format: "%.3f", systemDurationSeconds))s")
        
        // Target format: 48kHz stereo (system audio format)
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48000,
            channels: 2,
            interleaved: false
        ) else {
            throw AudioCaptureError.invalidAudioFormat
        }
        
        // Create converter for microphone (likely 16kHz mono -> 48kHz stereo)
        guard let micConverter = AVAudioConverter(
            from: micFile.processingFormat,
            to: targetFormat
        ) else {
            throw AudioCaptureError.invalidAudioFormat
        }
        
        // Settings for output CAF + Apple Lossless
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatAppleLossless,
            AVSampleRateKey: 48000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitDepthHintKey: 16
        ]
        
        // Create output file
        let outputFile = try AVAudioFile(
            forWriting: outputURL,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        
        // Buffer size: 0.1 second at 48kHz
        let bufferSize: AVAudioFrameCount = 4800
        let micInputBufferSize = max(
            AVAudioFrameCount((micFile.processingFormat.sampleRate * 0.1).rounded()),
            1
        )
        let micToTargetRatio = targetFormat.sampleRate / micFile.processingFormat.sampleRate

        // M1: the mix is as long as the longer track; the shorter one (either side) is padded with silence.
        let expectedFrames = MixPlan.outputFrames(
            micFrames: micFile.length,
            micRate: micFile.processingFormat.sampleRate,
            systemFrames: systemFile.length,
            systemRate: systemFile.processingFormat.sampleRate,
            targetRate: targetFormat.sampleRate
        )

        diagnosticLog("Target format: \(describe(format: targetFormat))")
        diagnosticLog("micInputBufferSize=\(micInputBufferSize), systemBufferSize=\(bufferSize), micToTargetRatio=\(String(format: "%.6f", micToTargetRatio))")
        diagnosticLog("Expected mix length: \(expectedFrames) frames")
        
        var totalFrames: AVAudioFrameCount = 0
        var micExhausted = false
        var systemExhausted = false
        var iteration = 0

        while !(micExhausted && systemExhausted) {
            iteration += 1

            // Mic chunk converted to the target format (empty once the mic file is exhausted)
            var convertedMicBuffer: AVAudioPCMBuffer?
            if !micExhausted {
                guard let micBuffer = AVAudioPCMBuffer(
                    pcmFormat: micFile.processingFormat,
                    frameCapacity: micInputBufferSize
                ) else { break }

                do {
                    try micFile.read(into: micBuffer)
                } catch {
                    micBuffer.frameLength = 0
                }

                if micBuffer.frameLength == 0 {
                    micExhausted = true
                } else {
                    // Convert mic to target format (resample + mono->stereo)
                    let convertedCapacity = max(
                        AVAudioFrameCount(Double(micBuffer.frameLength) * micToTargetRatio) + 1,
                        bufferSize
                    )

                    guard let converted = AVAudioPCMBuffer(
                        pcmFormat: targetFormat,
                        frameCapacity: convertedCapacity
                    ) else { break }

                    var error: NSError?
                    nonisolated(unsafe) var inputProvided = false

                    let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
                        if inputProvided {
                            outStatus.pointee = .noDataNow
                            return nil
                        }

                        inputProvided = true
                        outStatus.pointee = .haveData
                        return micBuffer
                    }

                    let conversionStatus = micConverter.convert(
                        to: converted,
                        error: &error,
                        withInputFrom: inputBlock
                    )

                    if conversionStatus == .error || error != nil {
                        throw AudioCaptureError.writeError(
                            "Mic conversion failed: \(error?.localizedDescription ?? "unknown error")"
                        )
                    }
                    convertedMicBuffer = converted
                }
            }

            // System chunk: as long as the mic chunk while the mic lasts, otherwise a fixed block
            let micChunkFrames = convertedMicBuffer?.frameLength ?? 0
            var systemBuffer: AVAudioPCMBuffer?
            if !systemExhausted {
                let wanted = max(bufferSize, micChunkFrames)
                guard let buffer = AVAudioPCMBuffer(
                    pcmFormat: systemFile.processingFormat,
                    frameCapacity: wanted
                ) else { break }

                try? systemFile.read(into: buffer, frameCount: micChunkFrames > 0 ? micChunkFrames : bufferSize)
                if buffer.frameLength == 0 {
                    systemExhausted = true
                } else {
                    systemBuffer = buffer
                }
            }

            let micPart = convertedMicBuffer ?? Self.silentBuffer(format: targetFormat, frames: 0)
            guard let micPart, micPart.frameLength > 0 || systemBuffer != nil else { continue }
            let systemPart = systemBuffer ?? Self.silentBuffer(format: systemFile.processingFormat, frames: 0)
            guard let systemPart else { break }

            // Mix buffers (the shorter side is read as silence)
            let mixedBuffer = mixBuffers(
                mic: micPart,
                system: systemPart,
                micGain: micGain,
                systemGain: systemGain
            )

            guard mixedBuffer.frameLength > 0 else { continue }

            // Write to output
            try outputFile.write(from: mixedBuffer)
            totalFrames += mixedBuffer.frameLength

            if shouldEmitIterationDiagnostics(iteration: iteration) {
                diagnosticLog(
                    "iter=\(iteration) micOut=\(micPart.frameLength) " +
                    "sys=\(systemPart.frameLength) mixed=\(mixedBuffer.frameLength) total=\(totalFrames)"
                )
            }
        }
        
        let duration = Double(totalFrames) / 48000.0
        print("✅ Mixed audio: \(String(format: "%.1f", duration))s, \(totalFrames) frames")
        diagnosticLog("Mix completed in \(iteration) iterations")
    }
    
    // MARK: - Private Methods
    
    /// Mix two audio buffers with gain control
    private nonisolated static func mixBuffers(
        mic: AVAudioPCMBuffer,
        system: AVAudioPCMBuffer,
        micGain: Float,
        systemGain: Float
    ) -> AVAudioPCMBuffer {
        let frameLength = max(mic.frameLength, system.frameLength)
        
        guard let mixedBuffer = AVAudioPCMBuffer(
            pcmFormat: mic.format,
            frameCapacity: frameLength
        ) else {
            return mic
        }
        
        mixedBuffer.frameLength = frameLength
        
        let channelCount = Int(mic.format.channelCount)
        let systemChannels = Int(system.format.channelCount)
        
        guard let micData = mic.floatChannelData,
              let systemData = system.floatChannelData,
              let mixedData = mixedBuffer.floatChannelData else {
            return mic
        }

        let micFrames = Int(mic.frameLength)
        let systemFrames = Int(system.frameLength)
        
        for channel in 0..<channelCount {
            let micSamples = micData[channel]
            let systemSamples = systemData[min(channel, systemChannels - 1)]
            let mixedSamples = mixedData[channel]
            
            for frame in 0..<Int(frameLength) {
                let micSample: Float = frame < micFrames ? micSamples[frame] : 0
                let systemSample: Float = frame < systemFrames ? systemSamples[frame] : 0
                mixedSamples[frame] = (micSample * micGain) + (systemSample * systemGain)
            }
        }
        
        return mixedBuffer
    }

    private nonisolated static func silentBuffer(format: AVAudioFormat, frames: AVAudioFrameCount) -> AVAudioPCMBuffer? {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(frames, 1)) else { return nil }
        buffer.frameLength = frames
        return buffer
    }

    private nonisolated static func describe(format: AVAudioFormat) -> String {
        "sampleRate=\(String(format: "%.1f", format.sampleRate))Hz channels=\(format.channelCount) commonFormat=\(format.commonFormat.rawValue) interleaved=\(format.isInterleaved)"
    }

    private nonisolated static func shouldEmitIterationDiagnostics(iteration: Int) -> Bool {
        iteration <= 5 || iteration % 100 == 0
    }

    private nonisolated static func diagnosticLog(_ message: String) {
        guard AppSettings.isDebugLogsEnabled else { return }
        print("🧪 [AudioMixer] \(message)")
    }
}
