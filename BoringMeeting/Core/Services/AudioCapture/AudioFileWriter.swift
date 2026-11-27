import Foundation
import AVFoundation

/// Writes audio buffers to CAF file with Apple Lossless compression
class AudioFileWriter {
    
    // MARK: - Private Properties
    
    private var audioFile: AVAudioFile?
    private let fileURL: URL
    private var isWriting = false
    private var totalFramesWritten: AVAudioFrameCount = 0
    
    /// Queue for sequential writes
    private let writeQueue = DispatchQueue(
        label: "org.ninil.boringmeeting.audiowriter",
        qos: .userInitiated
    )
    
    /// Audio format for the file
    private let fileFormat: AVAudioFormat

    /// Fixed file rate and channels (channels capped at 2). Never changes after init.
    private let fileSpec: AudioFormatSpec

    /// Converter for the current non-matching incoming format. Only touched on `writeQueue`.
    private var converter: AVAudioConverter?
    private var converterInputFormat: AVAudioFormat?
    /// Last rejected incoming format, so the callback fires once per format, not per buffer. Only touched on `writeQueue`.
    private var lastRejectedSpec: AudioFormatSpec?

    /// Called on the write queue when a buffer fails to write to disk
    var onWriteError: ((Error) -> Void)?

    /// Called once per rejected incoming format (unusable rate or no channels). Called on the write queue.
    var onFormatRejected: ((AudioFormatSpec) -> Void)?
    
    // MARK: - Initialization
    
    init(url: URL, sampleRate: Double, channels: AVAudioChannelCount) throws {
        self.fileURL = url

        // Channels are capped at 2 (AVAudioFormat fails for more without a layout)
        guard let spec = MicFormatPlan.fileSpec(
            forStart: AudioFormatSpec(sampleRate: sampleRate, channels: channels)
        ) else {
            throw AudioCaptureError.invalidAudioFormat
        }
        self.fileSpec = spec

        // Use PCM Int16 format (compatible with microphone and ALAC)
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: spec.sampleRate,
            channels: spec.channels,
            interleaved: false
        ) else {
            throw AudioCaptureError.invalidAudioFormat
        }
        
        self.fileFormat = format
    }
    
    deinit {
        finalize()
    }
    
    // MARK: - Public Methods
    
    /// Start writing to file
    func start() throws {
        guard !isWriting else {
            throw AudioCaptureError.alreadyRecording
        }
        
        // Settings for CAF + Apple Lossless
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatAppleLossless,
            AVSampleRateKey: fileFormat.sampleRate,
            AVNumberOfChannelsKey: fileFormat.channelCount,
            AVEncoderBitDepthHintKey: 16
        ]
        
        do {
            // Create CAF file - use Float32 for microphone input
            audioFile = try AVAudioFile(
                forWriting: fileURL,
                settings: settings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
            
            isWriting = true
            totalFramesWritten = 0
            
            print("✅ Audio file created: \(fileURL.lastPathComponent)")
            
        } catch {
            throw AudioCaptureError.fileCreationFailed(error.localizedDescription)
        }
    }
    
    /// Write audio buffer to file
    func write(_ buffer: AVAudioPCMBuffer) {
        guard isWriting, let file = audioFile else { return }
        guard buffer.frameLength > 0 else { return }
        
        writeQueue.async { [weak self] in
            self?.writeOnQueue(buffer, to: file)
        }
    }

    /// Runs on `writeQueue`. Equal formats go straight to the file (unchanged path);
    /// anything else is converted to the fixed file format first.
    private func writeOnQueue(_ buffer: AVAudioPCMBuffer, to file: AVAudioFile) {
        let incoming = buffer.format
        let processing = file.processingFormat
        let incomingSpec = AudioFormatSpec(sampleRate: incoming.sampleRate, channels: incoming.channelCount)

        let matchesProcessing = incoming.commonFormat == processing.commonFormat
            && incoming.isInterleaved == processing.isInterleaved

        let path = MicFormatPlan.decide(file: fileSpec, incoming: incomingSpec)
        switch path {
        case .direct where matchesProcessing:
            converter = nil
            converterInputFormat = nil
            lastRejectedSpec = nil
            writeToFile(buffer, file: file)

        case .direct:
            // Same rate and channels, different sample layout: identity channel map
            convertAndWrite(buffer, incoming: incoming, processing: processing,
                            channelMap: MicFormatPlan.channelMap(from: incomingSpec.channels, to: fileSpec.channels),
                            file: file)

        case .convert(let channelMap):
            convertAndWrite(buffer, incoming: incoming, processing: processing, channelMap: channelMap, file: file)

        case .reject:
            reject(incomingSpec)
        }
    }

    private func convertAndWrite(_ buffer: AVAudioPCMBuffer, incoming: AVAudioFormat, processing: AVAudioFormat,
                                 channelMap: [Int], file: AVAudioFile) {
        // Mic buffers are always float32 planar; anything else is dropped (skip path, logged)
        guard buffer.floatChannelData != nil else {
            print("❌ Mic buffer is not float planar, dropped")
            return
        }

        // One converter per incoming format, never recreated per buffer.
        // The sample-rate converter's priming/flush tail (a few ms) is not flushed at finalize; accepted.
        if converter == nil || converterInputFormat != incoming {
            guard let newConverter = AVAudioConverter(from: incoming, to: processing) else {
                reject(AudioFormatSpec(sampleRate: incoming.sampleRate, channels: incoming.channelCount))
                return
            }
            if !channelMap.isEmpty {
                newConverter.channelMap = channelMap.map { NSNumber(value: $0) }
            }
            converter = newConverter
            converterInputFormat = incoming
            print("🎤 Mic format \(incoming.sampleRate)Hz/\(incoming.channelCount)ch -> file \(fileSpec.sampleRate)Hz/\(fileSpec.channels)ch")
        }
        guard let converter else { return }

        let capacity = MicFormatPlan.outputCapacity(
            inputFrames: buffer.frameLength,
            inRate: incoming.sampleRate,
            outRate: processing.sampleRate
        )
        guard let output = AVAudioPCMBuffer(pcmFormat: processing, frameCapacity: capacity) else { return }

        // The converter consumes at most one internal block (4096 frames) per input and loses the rest of an
        // oversized buffer, so feed the input in slices of at most 4096 frames.
        let sliceFrames: AVAudioFrameCount = 4096
        var offset: AVAudioFrameCount = 0
        // The converter may return only part of the buffer per call (fixed internal block size),
        // so drain it until it reports no more output for this input.
        var iterations = 0
        while iterations < 64 {
            iterations += 1
            output.frameLength = 0
            var conversionError: NSError?
            let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
                guard offset < buffer.frameLength else {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                let count = min(sliceFrames, buffer.frameLength - offset)
                guard let src = buffer.floatChannelData,
                      let dst = AVAudioPCMBuffer(pcmFormat: incoming, frameCapacity: count),
                      let dstData = dst.floatChannelData else {
                    offset = buffer.frameLength
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                for channel in 0..<Int(incoming.channelCount) {
                    dstData[channel].update(from: src[channel] + Int(offset), count: Int(count))
                }
                dst.frameLength = count
                offset += count
                inputStatus.pointee = .haveData
                return dst
            }

            if status == .error {
                print("❌ Mic conversion error: \(conversionError?.localizedDescription ?? "unknown")")
                return
            }
            // A chunk with 0 frames is skipped, not an error
            guard output.frameLength > 0 else { return }
            writeToFile(output, file: file)
            // Keep draining (also after inputRanDry) until a call yields no frames
            if status == .endOfStream { return }
        }
    }

    private func writeToFile(_ buffer: AVAudioPCMBuffer, file: AVAudioFile) {
        do {
            try file.write(from: buffer)
            totalFramesWritten += buffer.frameLength
        } catch {
            print("❌ Audio write error: \(error.localizedDescription)")
            onWriteError?(error)
        }
    }

    private func reject(_ spec: AudioFormatSpec) {
        guard lastRejectedSpec != spec else { return }
        lastRejectedSpec = spec
        print("❌ Audio format rejected: \(spec.sampleRate)Hz, \(spec.channels)ch")
        onFormatRejected?(spec)
    }

    /// Finalize and close the file
    func finalize() {
        guard isWriting else { return }
        
        // Wait for all writes to complete
        writeQueue.sync {
            audioFile = nil
        }
        
        isWriting = false
        
        let duration = Double(totalFramesWritten) / fileFormat.sampleRate
        print("✅ Recording finalized: \(String(format: "%.1f", duration))s, \(totalFramesWritten) frames")
    }
    
    /// Get total recording duration
    var duration: TimeInterval {
        return Double(totalFramesWritten) / fileFormat.sampleRate
    }
    
    /// Get file size in bytes
    var fileSize: Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = attrs[.size] as? Int64 else {
            return 0
        }
        return size
    }
}
