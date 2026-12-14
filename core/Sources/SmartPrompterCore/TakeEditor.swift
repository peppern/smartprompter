import AVFoundation
import CoreImage

/// Turns a recorded take and its edit plan into a finished video.
public enum TakeEditor {
    struct EditorError: LocalizedError {
        var errorDescription: String?
    }

    /// How much every other segment is enlarged to hide a jump cut, and the point it grows from:
    /// centred, 40% of the way down the frame, where a face sits in a talking-head shot.
    static let punchIn = 1.09
    static let punchInAnchor = CGPoint(x: 0.5, y: 0.4)

    /// Writes the finished video for `plan` to `destination` (a QuickTime movie, H.264 and AAC), leaving `source` untouched:
    /// the kept stretches with cuts moved into the nearest quiet spot, short fades at every join, one gain for even loudness,
    /// a punch-in on every other segment to hide the jumps and, if `captions` is set, the plan's captions burned in.
    /// Cancelling the task stops the export and leaves no file behind.
    public static func export(_ source: URL, plan: EditPlan, captions: Bool, to destination: URL) async throws {
        let asset = AVURLAsset(url: source)
        guard let sourceVideo = try await asset.loadTracks(withMediaType: .video).first,
              let sourceAudio = try await asset.loadTracks(withMediaType: .audio).first
        else { throw EditorError(errorDescription: "The take needs both picture and sound.") }

        let envelope = try await measure(sourceAudio, of: asset)
        let ranges = Polish.snap(plan.keep, power: envelope.power, duration: try await asset.load(.duration).seconds)
        let gain = Polish.gain(loudness: envelope.loudness(in: ranges), peak: envelope.peak(in: ranges))
        let joins = Polish.joins(ranges)

        let composition = AVMutableComposition()
        let video = try await insert(ranges, of: sourceVideo, into: composition)
        let audio = try await insert(ranges, of: sourceAudio, into: composition)
        let (natural, transform, frameRate) = try await sourceVideo.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let upright = CGRect(origin: .zero, size: natural).applying(transform)
        let size = CGSize(width: abs(upright.width).rounded(), height: abs(upright.height).rounded())
        let shown = captions ? Polish.captions(plan.captions, keeping: ranges).compactMap { caption in
            CaptionArt.image(caption.text, frame: size).map { (caption.start, caption.end, $0) }
        } : []
        let frames = try await AVVideoComposition(applyingFiltersTo: composition) { request in
            let time = request.compositionTime.seconds
            let frame = CGRect(origin: .zero, size: request.renderSize)
            var image = request.sourceImage
            // Segments alternate between full frame and punched in; the switch lands exactly on the cut.
            if (joins.lastIndex { $0 <= time } ?? 0) % 2 == 1 {
                let anchor = CGPoint(x: frame.width * punchInAnchor.x, y: frame.height * (1 - punchInAnchor.y))
                image = image.transformed(by: CGAffineTransform(translationX: anchor.x, y: anchor.y)
                    .scaledBy(x: punchIn, y: punchIn)
                    .translatedBy(x: -anchor.x, y: -anchor.y))
            }
            if let caption = shown.first(where: { $0.0 <= time && time < $0.1 }) {
                image = caption.2.composited(over: image)
            }
            return AVCIImageFilteringResult(resultImage: image.cropped(to: frame))
        }

        // One reader each for picture and sound, so neither can stall waiting for the other to be read.
        let pictureReader = try AVAssetReader(asset: composition)
        let soundReader = try AVAssetReader(asset: composition)
        let videoOutput = AVAssetReaderVideoCompositionOutput(
            videoTracks: [video], videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        )
        videoOutput.videoComposition = frames
        let audioOutput = AVAssetReaderAudioMixOutput(audioTracks: [audio], audioSettings: pcm)
        let videoIn = pictureReader.outputProvider(for: videoOutput)
        let audioIn = soundReader.outputProvider(for: audioOutput)

        // Write beside the destination under a hidden name, and only move it into place once it is complete.
        let partial = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: partial) }
        let writer = try AVAssetWriter(outputURL: partial, fileType: .mov)
        let videoWriter = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: size.width,
            AVVideoHeightKey: size.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: size.width * size.height * Double(frameRate) * 0.16,
                AVVideoExpectedSourceFrameRateKey: frameRate,
            ],
            // Standard HD colour, so every player shows the same picture.
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        let audioWriter = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128_000,
        ])
        let videoOut = writer.inputReceiver(for: videoWriter)
        let audioOut = writer.inputReceiver(for: audioWriter)

        do {
            try pictureReader.start()
            try soundReader.start()
            try writer.start()
            writer.startSession(atSourceTime: .zero)
            // Picture and sound are written side by side, as the writer interleaves them. Each marks its input finished
            // however it stops, so the other is never left waiting for it.
            async let pictures: Void = {
                defer { videoOut.finish() }
                while let frame = try await videoIn.next() {
                    try Task.checkCancellation()
                    try await videoOut.append(frame)
                }
            }()
            async let sound: Void = {
                defer { audioOut.finish() }
                while let chunk = try await audioIn.next() {
                    try Task.checkCancellation()
                    let samples = try chunk.withUnsafeSampleBuffer { try samples($0) }
                    let leveled = try leveled(samples, at: chunk.presentationTimeStamp, gain: gain, joins: joins)
                    try await audioOut.append(CMReadySampleBuffer(unsafeBuffer: leveled))
                }
            }()
            _ = try await (pictures, sound)
            if let error = pictureReader.error ?? soundReader.error { throw error }
            writer.endSession(atSourceTime: composition.duration)
            await writer.finishWriting()
            if let error = writer.error { throw error }
        } catch {
            pictureReader.cancelReading()
            soundReader.cancelReading()
            writer.cancelWriting()
            throw error
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: partial, to: destination)
    }

    /// Every sample is read and written as 48 kHz mono float.
    private static let sampleRate = 48_000.0
    private static let pcm: [String: any Sendable] = [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
    ]
    private static let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!

    /// Adds `ranges` of `track` to `composition` back to back, keeping every track's cuts on the same clock.
    private static func insert(_ ranges: [TimeSpan], of track: AVAssetTrack, into composition: AVMutableComposition) async throws -> AVMutableCompositionTrack {
        guard let part = composition.addMutableTrack(withMediaType: track.mediaType, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw EditorError(errorDescription: "Can't build the edited video.")
        }
        let (transform, available) = try await track.load(.preferredTransform, .timeRange)
        part.preferredTransform = transform
        var cursor = CMTime.zero
        for range in ranges {
            let wanted = CMTimeRange(start: CMTime(seconds: range.start, preferredTimescale: 48_000), end: CMTime(seconds: range.end, preferredTimescale: 48_000))
            // Tracks can be a little shorter than the file.
            let present = wanted.intersection(available)
            if !present.isEmpty {
                try part.insertTimeRange(present, of: track, at: cursor + present.start - wanted.start)
            }
            cursor = cursor + wanted.duration
        }
        return part
    }

    /// Reads all of `track` once to find its quiet spots and loudness.
    static func measure(_ track: AVAssetTrack, of asset: AVAsset) async throws -> AudioEnvelope {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: pcm)
        let chunks = reader.outputProvider(for: output)
        try reader.start()
        var meter = LevelMeter()
        while let chunk = try await chunks.next() {
            try Task.checkCancellation()
            let samples = try chunk.withUnsafeSampleBuffer { try samples($0) }
            // Sound that starts late, as it can on the phone, is silence until then.
            let start = Int((chunk.presentationTimeStamp.seconds * sampleRate).rounded())
            if start > meter.count {
                meter.append(repeatElement(0, count: start - meter.count))
            }
            meter.append(samples)
        }
        if let error = reader.error { throw error }
        return meter.envelope
    }

    /// The samples of a 48 kHz mono float buffer.
    private static func samples(_ buffer: CMSampleBuffer) throws -> [Float] {
        var samples = [Float](repeating: 0, count: CMSampleBufferGetNumSamples(buffer))
        let status = samples.withUnsafeMutableBytes { bytes in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
            return CMSampleBufferCopyPCMDataIntoAudioBufferList(buffer, at: 0, frameCount: Int32(bytes.count / 4), into: &list)
        }
        guard status == noErr else { throw EditorError(errorDescription: "Can't read the sound.") }
        return samples
    }

    /// `samples` starting at `start` in the edited video, with the overall gain and the fades at `joins` applied, as a sample buffer.
    private static func leveled(_ samples: [Float], at start: CMTime, gain: Float, joins: [Double]) throws -> CMSampleBuffer {
        let first = start.seconds
        let last = first + Double(samples.count) / sampleRate
        let fading = first < Polish.endFade || last > joins.last! - Polish.endFade || joins.contains { abs($0 - first) < Polish.joinFade + last - first }
        var samples = samples
        for index in samples.indices {
            samples[index] *= fading ? gain * Polish.fade(at: first + Double(index) / sampleRate, joins: joins) : gain
        }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(sampleRate)), presentationTimeStamp: start, decodeTimeStamp: .invalid)
        var leveled: CMSampleBuffer?
        CMSampleBufferCreate(
            allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: format.formatDescription, sampleCount: samples.count,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &leveled
        )
        guard let leveled else { throw EditorError(errorDescription: "Can't write the sound.") }
        let status = samples.withUnsafeMutableBytes { bytes in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
            return CMSampleBufferSetDataBufferFromAudioBufferList(leveled, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: &list)
        }
        guard status == noErr else { throw EditorError(errorDescription: "Can't write the sound.") }
        return leveled
    }
}
