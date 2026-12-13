#if targetEnvironment(simulator)
import AVFoundation

/// Stands in for the camera and microphone in the iOS Simulator, which has neither.
/// Produces plain video frames and, if the SPEECH_FILE environment variable names an audio file, plays it as the voice.
final class SimulatedSource {
    static let videoSettings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 720, AVVideoHeightKey: 1280]
    static let audioSettings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1]

    private let timer: DispatchSourceTimer
    private let speech = ProcessInfo.processInfo.environment["SPEECH_FILE"].flatMap { try? AVAudioFile(forReading: URL(fileURLWithPath: $0)) }
    private var audioTime: CMTime?

    init(queue: DispatchQueue, emit: @escaping (CMSampleBuffer, _ isVideo: Bool) -> Void) {
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 30)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = CMClockGetTime(CMClockGetHostTimeClock())
            if let frame = Self.videoFrame(at: now) { emit(frame, true) }
            if let audio = self.nextAudio(startingAt: now) { emit(audio, false) }
        }
        timer.resume()
    }

    deinit { timer.cancel() }

    private static func videoFrame(at time: CMTime) -> CMSampleBuffer? {
        var pixels: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        CVPixelBufferCreate(nil, 720, 1280, kCVPixelFormatType_32BGRA, attributes, &pixels)
        guard let pixels else { return nil }
        CVPixelBufferLockBaseAddress(pixels, [])
        memset(CVPixelBufferGetBaseAddress(pixels), 0x40, CVPixelBufferGetDataSize(pixels))
        CVPixelBufferUnlockBaseAddress(pixels, [])

        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixels, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: pixels, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample
        )
        return sample
    }

    /// The next 1/30 s of the speech file, timed to follow on from the previous chunk.
    private func nextAudio(startingAt now: CMTime) -> CMSampleBuffer? {
        guard let speech else { return nil }
        let format = speech.processingFormat
        let frames = AVAudioFrameCount(format.sampleRate / 30)
        if speech.framePosition >= speech.length { speech.framePosition = 0 }  // loop the clip
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              (try? speech.read(into: buffer, frameCount: frames)) != nil, buffer.frameLength > 0
        else { return nil }

        let start = audioTime ?? now
        let rate = CMTimeScale(format.sampleRate)
        audioTime = start + CMTime(value: CMTimeValue(buffer.frameLength), timescale: rate)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: rate), presentationTimeStamp: start, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreate(
            allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: format.formatDescription, sampleCount: CMItemCount(buffer.frameLength),
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil,
            sampleBufferOut: &sample
        )
        guard let sample, CMSampleBufferSetDataBufferFromAudioBufferList(
            sample, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: buffer.audioBufferList
        ) == noErr else { return nil }
        return sample
    }
}
#endif
