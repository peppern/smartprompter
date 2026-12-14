import AVFoundation
import Testing
@testable import SmartPrompterCore

@Test @available(macOS 26, iOS 26, *)
func exportKeepsOnlyTheRangesWithVideoAndAudio() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appendingPathComponent("take.mov")
    let edited = folder.appendingPathComponent("take-edit.mov")
    try await writeMovie(to: source, seconds: 4)

    try await TakeEditor.export(source, keeping: [TimeSpan(start: 0, end: 1), TimeSpan(start: 2, end: 3.5)], to: edited)

    let asset = AVURLAsset(url: edited)
    let duration = try await asset.load(.duration).seconds
    #expect(abs(duration - 2.5) < 0.1, "duration \(duration)")
    #expect(try await asset.loadTracks(withMediaType: .video).count == 1)
    #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
    #expect(FileManager.default.fileExists(atPath: source.path))
}

/// A small real movie: grey frames at 30 fps and a tone, with the audio starting a little after the video as it does on the phone.
@available(macOS 26, iOS 26, *)
private func writeMovie(to url: URL, seconds: Int) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let video = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 284])
    let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1])
    let videoReceiver = writer.inputReceiver(for: video)
    let audioReceiver = writer.inputReceiver(for: audio)
    try writer.start()
    writer.startSession(atSourceTime: .zero)

    let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
    let chunk = AVAudioFrameCount(44100 / 30)
    for frame in 0..<(seconds * 30) {
        let time = CMTime(value: CMTimeValue(frame), timescale: 30)
        try await videoReceiver.append(CMReadySampleBuffer(unsafeBuffer: try videoFrame(at: time)))
        if frame >= 2 {
            let start = CMTime(value: CMTimeValue(frame) * CMTimeValue(chunk), timescale: 44100)
            try await audioReceiver.append(CMReadySampleBuffer(unsafeBuffer: try tone(format, frames: chunk, at: start)))
        }
    }
    videoReceiver.finish()
    audioReceiver.finish()
    await writer.finishWriting()
    #expect(writer.status == .completed)
}

private struct FixtureError: Error {}

private func videoFrame(at time: CMTime) throws -> CMSampleBuffer {
    var pixels: CVPixelBuffer?
    CVPixelBufferCreate(nil, 160, 284, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixels)
    guard let pixels else { throw FixtureError() }
    CVPixelBufferLockBaseAddress(pixels, [])
    memset(CVPixelBufferGetBaseAddress(pixels), 0x80, CVPixelBufferGetDataSize(pixels))
    CVPixelBufferUnlockBaseAddress(pixels, [])
    var format: CMVideoFormatDescription?
    CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixels, formatDescriptionOut: &format)
    guard let format else { throw FixtureError() }
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: time, decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixels, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
    guard let sample else { throw FixtureError() }
    return sample
}

private func tone(_ format: AVAudioFormat, frames: AVAudioFrameCount, at start: CMTime) throws -> CMSampleBuffer {
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { throw FixtureError() }
    buffer.frameLength = frames
    for i in 0..<Int(frames) {
        buffer.floatChannelData![0][i] = 0.2 * sin(Float(Int(start.value) + i) * 2 * .pi * 440 / 44100)
    }
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 44100), presentationTimeStamp: start, decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    CMSampleBufferCreate(
        allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
        formatDescription: format.formatDescription, sampleCount: CMItemCount(frames),
        sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil,
        sampleBufferOut: &sample
    )
    guard let sample, CMSampleBufferSetDataBufferFromAudioBufferList(
        sample, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: buffer.audioBufferList
    ) == noErr else { throw FixtureError() }
    return sample
}
