import AVFoundation
import CoreImage

/// Runs the camera and microphone, writes the take to disk, and hands out audio buffers and frames.
final class CaptureEngine: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate,
    AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable
{
    let session = AVCaptureSession()

    // Everything below is touched only on `queue`.
    private let queue = DispatchQueue(label: "smartprompter.capture")
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private let imageContext = CIContext()
    private var configured = false
    private var audioHandler: ((CMSampleBuffer) -> Void)?
    private var latestFrame: CVPixelBuffer?
    private var writer: AVAssetWriter?
    private var videoReceiver: AVAssetWriterInput.SampleBufferReceiver?
    private var audioReceiver: AVAssetWriterInput.SampleBufferReceiver?
    /// Capture timestamp of the file's first frame, once writing has begun: time zero of the video.
    private var sessionStart: CMTime?
    #if targetEnvironment(simulator)
    private var simulated: SimulatedSource?
    #endif

    struct CaptureError: LocalizedError {
        var errorDescription: String?
    }

    /// Asks for camera and microphone access; false if either is denied.
    static func requestAccess() async -> Bool {
        let video = await AVCaptureDevice.requestAccess(for: .video)
        let audio = await AVCaptureDevice.requestAccess(for: .audio)
        return video && audio
    }

    func start() throws {
        #if targetEnvironment(simulator)
        queue.sync {
            guard simulated == nil else { return }
            simulated = SimulatedSource(queue: queue) { [weak self] buffer, isVideo in
                self?.process(buffer, isVideo: isVideo)
            }
        }
        #else
        try queue.sync {
            if !configured {
                try configure()
                configured = true
            }
            if !session.isRunning { session.startRunning() }
        }
        #endif
    }

    func stop() {
        #if targetEnvironment(simulator)
        queue.async { self.simulated = nil }
        #else
        queue.async { self.session.stopRunning() }
        #endif
    }

    func setAudioHandler(_ handler: ((CMSampleBuffer) -> Void)?) {
        queue.async { self.audioHandler = handler }
    }

    private func configure() throws {
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
              let microphone = AVCaptureDevice.default(for: .audio)
        else { throw CaptureError(errorDescription: "No camera or microphone is available.") }

        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.sessionPreset = .high
        for input in [try AVCaptureDeviceInput(device: camera), try AVCaptureDeviceInput(device: microphone)] {
            guard session.canAddInput(input) else { throw CaptureError(errorDescription: "Can't use \(input.device.localizedName).") }
            session.addInput(input)
        }
        videoOutput.setSampleBufferDelegate(self, queue: queue)
        audioOutput.setSampleBufferDelegate(self, queue: queue)
        for output in [videoOutput, audioOutput] as [AVCaptureOutput] {
            guard session.canAddOutput(output) else { throw CaptureError(errorDescription: "Can't set up recording.") }
            session.addOutput(output)
        }
        // Deliver portrait frames so the file needs no rotation metadata.
        if let connection = videoOutput.connection(with: .video), connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
    }

    func startRecording(to url: URL) throws {
        try queue.sync {
            let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
            #if targetEnvironment(simulator)
            let video = AVAssetWriterInput(mediaType: .video, outputSettings: SimulatedSource.videoSettings)
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: SimulatedSource.audioSettings)
            #else
            let video = AVAssetWriterInput(
                mediaType: .video,
                outputSettings: videoOutput.recommendedVideoSettingsForAssetWriter(writingTo: .mov)
            )
            let audio = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mov)
            )
            #endif
            guard writer.canAdd(video), writer.canAdd(audio) else {
                throw CaptureError(errorDescription: "Can't write the video file.")
            }
            videoReceiver = writer.inputReceiver(for: video)
            audioReceiver = writer.inputReceiver(for: audio)
            try writer.start()
            self.writer = writer
            sessionStart = nil
        }
    }

    /// Finishes the file and returns its URL and the capture timestamp its time zero corresponds to, or nil if nothing was written.
    func stopRecording() async -> (url: URL, start: CMTime)? {
        let (writer, start) = queue.sync {
            let current = (self.writer, sessionStart)
            videoReceiver?.finish()
            audioReceiver?.finish()
            self.writer = nil
            videoReceiver = nil
            audioReceiver = nil
            return current
        }
        guard let writer, let start else { return nil }
        await writer.finishWriting()
        return writer.status == .completed ? (writer.outputURL, start) : nil
    }

    /// The most recent camera frame as a small JPEG, for the coach to look at.
    func snapshotJPEG(maxDimension: CGFloat = 512) -> Data? {
        guard let frame = queue.sync(execute: { latestFrame }) else { return nil }
        let image = CIImage(cvPixelBuffer: frame)
        let scale = min(1, maxDimension / max(image.extent.width, image.extent.height))
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return imageContext.jpegRepresentation(of: scaled, colorSpace: CGColorSpaceCreateDeviceRGB())
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        process(sampleBuffer, isVideo: output === videoOutput)
    }

    private func process(_ sampleBuffer: CMSampleBuffer, isVideo: Bool) {
        if isVideo {
            latestFrame = CMSampleBufferGetImageBuffer(sampleBuffer)
        } else {
            audioHandler?(sampleBuffer)
        }

        guard let writer else { return }
        if sessionStart == nil {
            // Start the file on a video frame so it never opens on black.
            guard isVideo else { return }
            let start = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            writer.startSession(atSourceTime: start)
            sessionStart = start
        }
        // Drops the buffer rather than stalling capture if the writer is momentarily busy.
        _ = try? (isVideo ? videoReceiver : audioReceiver)?.appendImmediately(CMReadySampleBuffer(unsafeBuffer: sampleBuffer))
    }
}
