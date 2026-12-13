import AVFoundation
import SmartPrompterCore
import Speech

/// On-device live transcription of the microphone audio coming out of the capture session.
final class LiveTranscriber: @unchecked Sendable {
    /// Called off the main thread with each finalized segment (or nil) and the current unfinished text.
    var onUpdate: ((TranscriptSegment?, String) -> Void)?

    private var analyzer: SpeechAnalyzer?
    private var converter: AnalyzerInputConverter?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var results: Task<Void, Never>?

    struct TranscriberError: LocalizedError {
        var errorDescription: String?
    }

    /// Loads the speech model (downloading it the first time) and starts listening for `append`.
    func start() async throws {
        var locale = await SpeechTranscriber.supportedLocale(equivalentTo: .current)
        if locale == nil {
            locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US"))
        }
        guard let locale else {
            throw TranscriberError(errorDescription: "Live transcription isn't available on this device.")
        }

        let transcriber = SpeechTranscriber(locale: locale, preset: .timeIndexedProgressiveTranscription)
        if let download = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await download.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let converter = try await AnalyzerInputConverter.converter(compatibleWith: [transcriber])
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        try await analyzer.start(inputSequence: stream)

        results = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    if result.isFinal {
                        let segment = TranscriptSegment(text: text, start: result.range.start.seconds, end: result.range.end.seconds)
                        self?.onUpdate?(segment, "")
                    } else {
                        self?.onUpdate?(nil, text)
                    }
                }
            } catch {
                // The take keeps recording; the transcript just stops here.
            }
        }
        self.analyzer = analyzer
        self.converter = converter
        self.input = continuation
    }

    /// Feeds one microphone buffer. Call from a single queue.
    func append(_ sampleBuffer: CMSampleBuffer) {
        guard let converter, let input, let buffer = Self.pcmBuffer(from: sampleBuffer),
              let converted = try? converter.convert(buffer, at: nil)
        else { return }
        for item in converted {
            input.yield(item)
        }
    }

    /// Stops listening and waits for the last words to be finalized.
    func finish() async {
        input?.finish()
        input = nil
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        await results?.value
    }

    private static func pcmBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard let description = CMSampleBufferGetFormatDescription(sampleBuffer),
              let format = AVAudioFormat(formatDescription: description),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)
        else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList
        )
        return status == noErr ? buffer : nil
    }
}
