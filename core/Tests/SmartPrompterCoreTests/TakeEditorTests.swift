import AVFoundation
import Testing
@testable import SmartPrompterCore

@Test func exportKeepsOnlyTheRangesWithVideoAndAudio() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appendingPathComponent("take.mov")
    let edited = folder.appendingPathComponent("take-edit.mov")
    try await writeMovie(to: source, seconds: 4)
    let plan = EditPlan(
        keep: [TimeSpan(start: 0, end: 1), TimeSpan(start: 2, end: 3.5)], summary: "",
        captions: [Caption(start: 0.1, end: 0.9, text: "Here's one"), Caption(start: 2.2, end: 3.3, text: "¿Y otro? ¡Sí!")]
    )

    try await TakeEditor.export(source, plan: plan, captions: true, to: edited)

    // Each cut may move up to 120 ms to the quietest spot, so the length is that of the snapped ranges.
    let original = AVURLAsset(url: source)
    let envelope = try await TakeEditor.measure(try #require(try await original.loadTracks(withMediaType: .audio).first), of: original)
    let expected = Polish.joins(Polish.snap(plan.keep, power: envelope.power, duration: 4)).last!
    #expect(abs(expected - 2.5) <= 0.24)
    let asset = AVURLAsset(url: edited)
    let duration = try await asset.load(.duration).seconds
    #expect(abs(duration - expected) < 0.05, "duration \(duration), expected \(expected)")
    let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let audio = try #require(try await asset.loadTracks(withMediaType: .audio).first)
    let pictures = try await video.load(.timeRange).duration.seconds
    let sound = try await audio.load(.timeRange).duration.seconds
    #expect(abs(pictures - sound) < 0.05, "video \(pictures) audio \(sound)")
    #expect(abs(pictures - expected) < 0.05, "video \(pictures)")
    #expect(FileManager.default.fileExists(atPath: source.path))
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["take-edit.mov", "take.mov"])
}

@Test func exportTurnsRotatedVideoUpright() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appendingPathComponent("take.mov")
    let edited = folder.appendingPathComponent("take-edit.mov")
    // Landscape pixels flagged to show as portrait, as the front camera records.
    try await writeMovie(to: source, seconds: 2, width: 284, height: 160, transform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 160, ty: 0))

    try await TakeEditor.export(source, plan: EditPlan(keep: [TimeSpan(start: 0.5, end: 1.5)], summary: ""), captions: false, to: edited)

    let video = try #require(try await AVURLAsset(url: edited).loadTracks(withMediaType: .video).first)
    let (size, transform) = try await video.load(.naturalSize, .preferredTransform)
    #expect(size == CGSize(width: 160, height: 284))
    #expect(transform == .identity)
}

@Test(.timeLimit(.minutes(1))) func cancellingAnExportLeavesNoFile() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appendingPathComponent("take.mov")
    let edited = folder.appendingPathComponent("take-edit.mov")
    try await writeMovie(to: source, seconds: 4)

    // Cancel at several points, from before reading starts to the middle of writing.
    for delay in [0, 0.05, 0.1, 0.2, 0.3] {
        let export = Task { try await TakeEditor.export(source, plan: EditPlan(keep: [TimeSpan(start: 0, end: 4)], summary: ""), captions: true, to: edited) }
        try await Task.sleep(for: .seconds(delay))
        export.cancel()
        do {
            try await export.value
            try FileManager.default.removeItem(at: edited)  // it finished before the cancel landed
        } catch {
            #expect(error is CancellationError, "after \(delay) s: \(error)")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["take.mov"], "after \(delay) s")
    }
}

/// A small real movie: grey frames at 30 fps and a tone, with the audio starting a little after the video as it does on the phone.
private func writeMovie(to url: URL, seconds: Int, width: Int = 160, height: Int = 284, transform: CGAffineTransform = .identity) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let video = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
    video.transform = transform
    let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1])
    let videoReceiver = writer.inputReceiver(for: video)
    let audioReceiver = writer.inputReceiver(for: audio)
    try writer.start()
    writer.startSession(atSourceTime: .zero)

    let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
    let chunk = AVAudioFrameCount(44100 / 30)
    for frame in 0..<(seconds * 30) {
        let time = CMTime(value: CMTimeValue(frame), timescale: 30)
        try await videoReceiver.append(CMReadySampleBuffer(unsafeBuffer: try videoFrame(at: time, width: width, height: height)))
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

private func videoFrame(at time: CMTime, width: Int, height: Int) throws -> CMSampleBuffer {
    var pixels: CVPixelBuffer?
    CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixels)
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
