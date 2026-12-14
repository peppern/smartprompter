#if targetEnvironment(simulator)
import AVFoundation
import UIKit

/// Stands in for the camera and microphone in the iOS Simulator, which has neither.
/// Produces portrait frames the size a phone records, with a face to frame and a running clock, and, if the SPEECH_FILE
/// environment variable names an audio file, plays it as the voice.
final class SimulatedSource {
    static let size = CGSize(width: 1080, height: 1920)
    /// H.264, not the phone's HEVC: the simulator's HEVC encoder falls behind and drops most of a second of frames at every keyframe.
    static let videoSettings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height]

    private let timer: DispatchSourceTimer
    private let speech = ProcessInfo.processInfo.environment["SPEECH_FILE"].flatMap { try? AVAudioFile(forReading: URL(fileURLWithPath: $0)) }
    private var audioTime: CMTime?
    /// When the clip last started from its beginning: zero of the clock drawn on the frames.
    private var clipStart: CMTime?

    init(queue: DispatchQueue, emit: @escaping (CMSampleBuffer, _ isVideo: Bool) -> Void) {
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 30)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = CMClockGetTime(CMClockGetHostTimeClock())
            let start = self.clipStart ?? now
            self.clipStart = start
            if let frame = Self.videoFrame(at: now, clock: (now - start).seconds) { emit(frame, true) }
            if let audio = self.nextAudio(startingAt: now) { emit(audio, false) }
        }
        timer.resume()
    }

    deinit { timer.cancel() }

    /// Plays the clip from its beginning, in step with the next video frame. Call on the source's queue.
    func restartSpeech() {
        speech?.framePosition = 0
        audioTime = nil
        clipStart = nil
    }

    private static func videoFrame(at time: CMTime, clock: Double) -> CMSampleBuffer? {
        var pixels: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, attributes, &pixels)
        guard let pixels else { return nil }
        CVPixelBufferLockBaseAddress(pixels, [])
        if let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pixels), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) {
            draw(in: context, clock: clock)
        }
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

    /// A head and shoulders on a grid, a dot circling the head and the seconds since the clip started,
    /// so framing, punch-ins and where the cuts fall show in the video.
    private static func draw(in context: CGContext, clock: Double) {
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }

        UIColor(white: 0.22, alpha: 1).setFill()
        UIRectFill(CGRect(origin: .zero, size: size))
        UIColor(white: 0.3, alpha: 1).setFill()
        for x in stride(from: 0, to: size.width, by: 120) { UIRectFill(CGRect(x: x, y: 0, width: 2, height: size.height)) }
        for y in stride(from: 0, to: size.height, by: 120) { UIRectFill(CGRect(x: 0, y: y, width: size.width, height: 2)) }

        let face = CGPoint(x: size.width / 2, y: size.height * 0.4)
        UIColor(red: 0.25, green: 0.4, blue: 0.6, alpha: 1).setFill()
        UIBezierPath(roundedRect: CGRect(x: 140, y: face.y + 300, width: 800, height: 900), cornerRadius: 300).fill()
        UIColor(red: 0.9, green: 0.72, blue: 0.6, alpha: 1).setFill()
        UIBezierPath(ovalIn: CGRect(x: face.x - 230, y: face.y - 290, width: 460, height: 580)).fill()
        UIColor(white: 0.1, alpha: 1).setFill()
        for dx in [-90.0, 90.0] { UIBezierPath(ovalIn: CGRect(x: face.x + dx - 28, y: face.y - 80, width: 56, height: 56)).fill() }
        UIBezierPath(roundedRect: CGRect(x: face.x - 90, y: face.y + 120, width: 180, height: 30), cornerRadius: 15).fill()

        let angle = clock * .pi / 2  // once round every 4 s
        UIColor.yellow.setFill()
        UIBezierPath(ovalIn: CGRect(x: face.x + 380 * cos(angle) - 30, y: face.y + 380 * sin(angle) - 30, width: 60, height: 60)).fill()

        let text = String(format: "%.2f s", clock) as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 110, weight: .bold), .foregroundColor: UIColor.white,
        ]
        let width = text.size(withAttributes: attributes).width
        text.draw(at: CGPoint(x: (size.width - width) / 2, y: 120), withAttributes: attributes)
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
