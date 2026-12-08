import Foundation
import AVFoundation
import os

/// Writes audio buffers to CAF file with Apple Lossless compression
class AudioFileWriter {
    
    // MARK: - Private Properties
    
    private var audioFile: AVAudioFile?
    private let fileURL: URL
    private var isWriting = false
    /// Written on `writeQueue`, read from any thread (the manager reads it mid-recording): lock-protected.
    private let frameCount = OSAllocatedUnfairLock<Int64>(initialState: 0)
    private var totalFramesWritten: Int64 {
        get { frameCount.withLock { $0 } }
        set { frameCount.withLock { $0 = newValue } }
    }
    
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

    /// Host-clock second that frame 0 of the file corresponds to. Set by the first timed buffer. Only touched on `writeQueue`.
    private var timelineStart: TimeInterval?
    /// Audio dropped in a row as overlapping. Only touched on `writeQueue`.
    private var droppedSeconds: TimeInterval = 0
    private static let maxDroppedSeconds: TimeInterval = 1
    /// Host second the session started at, set by `anchor`; consumed by the first buffer. Only touched on `writeQueue`.
    private var anchorHost: TimeInterval?
    /// One-shot gap limit set by `allowLongGap`; consumed by the next timed buffer. Only touched on `writeQueue`.
    private var longGapLimit: TimeInterval?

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
            timelineStart = nil
            droppedSeconds = 0
            
            print("✅ Audio file created: \(fileURL.lastPathComponent)")
            
        } catch {
            throw AudioCaptureError.fileCreationFailed(error.localizedDescription)
        }
    }
    
    /// For a source that attaches after the session started: the first buffer is preceded by silence so the file
    /// lines up with the session timeline (host seconds). Call after `start()` and before the first write.
    func anchor(sessionStartHost: TimeInterval) {
        guard sessionStartHost.isFinite, sessionStartHost >= 0 else { return }
        writeQueue.async { [weak self] in
            self?.anchorHost = sessionStartHost
        }
    }

    /// One-shot, for a source that returns after a loss: the next timed buffer may fill a gap up to `limit` seconds
    /// (instead of `GapFiller.maxGap`), and the re-anchor guard uses the same limit for that buffer.
    func allowLongGap(upTo limit: TimeInterval) {
        guard limit.isFinite, limit > 0 else { return }
        writeQueue.async { [weak self] in
            self?.longGapLimit = limit
        }
    }

    /// A source that re-attaches with the same rejected format must be reported again (the dedupe is per attach).
    func resetFormatRejection() {
        writeQueue.async { [weak self] in
            self?.lastRejectedSpec = nil
        }
    }

    /// Write audio buffer to file
    /// `time` is the buffer's capture time. With a valid host time, gaps are filled with silence on the
    /// write queue; without one the buffer is simply appended.
    func write(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime? = nil) {
        guard isWriting else { return }
        guard buffer.frameLength > 0 else { return }

        // Plain value computed here; all gap logic runs on the write queue
        let seconds: TimeInterval? = {
            guard let time, time.isHostTimeValid else { return nil }
            return AVAudioTime.seconds(forHostTime: time.hostTime)
        }()

        // Host time of the arrival: the fallback for an anchored first buffer that carries no usable time
        let arrival = AVAudioTime.seconds(forHostTime: mach_absolute_time())

        writeQueue.async { [weak self] in
            // `finalize()` clears the file on this queue: nothing is written after it returned
            guard let self, let file = self.audioFile else { return }
            self.writeOnQueue(buffer, at: seconds, arrival: arrival, to: file)
        }
    }

    /// Runs on `writeQueue`. Inserts silence for a timestamp gap, drops overlapping buffers, then writes.
    private func writeOnQueue(_ buffer: AVAudioPCMBuffer, at seconds: TimeInterval?, arrival: TimeInterval,
                              to file: AVAudioFile) {
        // A late source: silence up to the first buffer, then the timeline continues right after it
        if let anchor = anchorHost {
            anchorHost = nil
            let rate = fileSpec.sampleRate
            let lead = SessionTimeline.leadFrames(sessionStart: anchor, firstBuffer: seconds, attachedAt: arrival, sampleRate: rate)
            if lead > 0 {
                insertSilence(frames: lead, file: file)
                if let seconds, seconds.isFinite, seconds >= 0 {
                    timelineStart = seconds - Double(totalFramesWritten) / rate
                }
            }
        }
        if let seconds, seconds.isFinite, seconds >= 0 {
            let rate = fileSpec.sampleRate
            let written = totalFramesWritten
            // A returning source may fill a longer gap once; everything else keeps the usual limit
            let limit = longGapLimit ?? GapFiller.maxGap
            longGapLimit = nil
            // The first timed buffer anchors the timeline
            var first = timelineStart ?? (seconds - Double(written) / rate)
            let gap = seconds - (first + Double(written) / rate)
            if abs(gap) > limit {
                // Clock anomaly (jump, new stream with a restarted timeline): re-anchor, write without filling
                first = seconds - Double(written) / rate
                print("⚠️ Audio timeline re-anchored after a \(String(format: "%.1f", gap))s jump")
                droppedSeconds = 0
            }
            timelineStart = first
            switch GapFiller.decide(firstTime: first, framesWritten: written, sampleRate: rate, bufferTime: seconds, maxGap: limit) {
            case .write:
                droppedSeconds = 0
            case .insertSilence(let frames):
                droppedSeconds = 0
                insertSilence(frames: frames, file: file)
            case .dropDuplicate:
                // Short overlaps are dropped; a persistent backward offset re-anchors instead of dropping the rest
                droppedSeconds += Double(buffer.frameLength) / max(buffer.format.sampleRate, 1)
                if droppedSeconds <= Self.maxDroppedSeconds { return }
                timelineStart = seconds - Double(written) / rate
                droppedSeconds = 0
                print("⚠️ Audio timeline re-anchored after dropping overlapping audio")
            }
        }
        writeConverting(buffer, to: file)
    }

    /// Writes zeros in chunks of at most one second, in the file's processing format (file sample rate).
    private func insertSilence(frames: Int64, file: AVAudioFile) {
        let processing = file.processingFormat
        let maxChunk = Int64(max(processing.sampleRate, 1))
        let pieces = GapFiller.chunks(frames, maxChunk: maxChunk)
        guard let first = pieces.first,
              let silence = AVAudioPCMBuffer(pcmFormat: processing, frameCapacity: AVAudioFrameCount(first)),
              let data = silence.floatChannelData else { return }
        for channel in 0..<Int(processing.channelCount) {
            data[channel].update(repeating: 0, count: Int(silence.frameCapacity))
        }
        print("🔇 Filling \(String(format: "%.2f", Double(frames) / processing.sampleRate))s gap with silence")
        for piece in pieces {
            silence.frameLength = AVAudioFrameCount(piece)
            if let error = writeToFile(silence, file: file, reportError: false) {
                // Report once per fill and stop
                onWriteError?(error)
                return
            }
        }
    }

    /// Runs on `writeQueue`. Equal formats go straight to the file (unchanged path);
    /// anything else is converted to the fixed file format first.
    private func writeConverting(_ buffer: AVAudioPCMBuffer, to file: AVAudioFile) {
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

    /// Returns the error when the write failed (it is reported through `onWriteError` only if `reportError`).
    @discardableResult
    private func writeToFile(_ buffer: AVAudioPCMBuffer, file: AVAudioFile, reportError: Bool = true) -> Error? {
        do {
            try file.write(from: buffer)
            frameCount.withLock { $0 += Int64(buffer.frameLength) }
            return nil
        } catch {
            print("❌ Audio write error: \(error.localizedDescription)")
            if reportError { onWriteError?(error) }
            return error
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
    
    /// Frames written so far (read after `finalize()` for the final count)
    var framesWritten: Int64 {
        totalFramesWritten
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
