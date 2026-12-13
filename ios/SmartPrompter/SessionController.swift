import Foundation
import Observation
import SmartPrompterCore

/// Drives one session from brief to review and owns everything the screens show.
@MainActor @Observable
final class SessionController {
    enum Phase { case setup, planning, ready, starting, recording, finishing, review }

    var phase = Phase.setup
    var brief = Brief()
    var outline = Outline()
    var beatIndex = 0
    var donePoints: Set<Int> = []
    var cue = ""
    var note: String?
    var segments: [TranscriptSegment] = []
    var liveText = ""
    var elapsed: Double = 0
    var message: String?
    var takeURL: URL?
    /// Whether an LLM coach is steering the prompter; otherwise the speaker taps to advance.
    var isCoached = false

    let capture = CaptureEngine()
    private var transcriber: LiveTranscriber?
    private var beatMarks: [BeatMark] = []
    private var ticker: Task<Void, Never>?
    private var coaching: Task<Void, Never>?

    var transcript: String { segments.map(\.text).joined(separator: " ") }
    var wordsPerMinute: Int? { Delivery.wordsPerMinute(segments, now: elapsed) }

    /// Turns the brief into an outline and opens the camera.
    func plan() async {
        phase = .planning
        message = nil
        outline = .local(from: brief.context)
        isCoached = Settings.coach != nil
        if let coach = Settings.coach {
            do {
                outline = try await coach.plan(brief)
            } catch {
                message = "Couldn't plan with the model, so this is a basic outline. \(error.localizedDescription)"
            }
        }
        guard await CaptureEngine.requestAccess() else {
            message = "SmartPrompter needs camera and microphone access. Turn them on in the Settings app."
            phase = .setup
            return
        }
        do {
            try capture.start()
        } catch {
            message = error.localizedDescription
            phase = .setup
            return
        }
        showBeat(0)
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["DEMO_COACH"] != nil { showDemoCoach() }
        #endif
        phase = .ready
    }

    #if targetEnvironment(simulator)
    /// Fills the prompter with what a coached session looks like, to check the layout without an API key.
    private func showDemoCoach() {
        isCoached = true
        outline = Outline(beats: [
            Beat(title: "Hook", points: ["Freezing up on camera", "Scripts sound stiff"]),
            Beat(title: "Why I built it", points: ["Wanted a director, not a script", "Listens while you talk", "Cues what's next"]),
            Beat(title: "How coaching works", points: ["On-device transcription", "Model follows your outline"]),
            Beat(title: "What's next", points: ["Automatic editing", "Ask for feedback"]),
        ])
        beatIndex = 1
        donePoints = [0]
        cue = "Explain how it listens while you talk"
        note = "Slow down a little"
    }
    #endif

    func startRecording() async {
        phase = .starting
        segments = []
        liveText = ""
        elapsed = 0
        beatMarks = [BeatMark(beat: 0, time: 0)]
        showBeat(0)
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["DEMO_COACH"] != nil { showDemoCoach() }
        #endif

        let transcriber = LiveTranscriber()
        transcriber.onUpdate = { [weak self] segment, live in
            Task { @MainActor in
                if let segment { self?.segments.append(segment) }
                self?.liveText = live
            }
        }
        do {
            try await transcriber.start()
            capture.setAudioHandler { transcriber.append($0) }
            self.transcriber = transcriber
        } catch {
            message = "Recording without live transcription. \(error.localizedDescription)"
        }

        let url = Self.takesFolder.appendingPathComponent("take-\(Int(Date().timeIntervalSince1970)).mov")
        do {
            try capture.startRecording(to: url)
        } catch {
            message = error.localizedDescription
            phase = .ready
            return
        }
        phase = .recording

        let started = Date()
        ticker = Task {
            while !Task.isCancelled {
                elapsed = Date().timeIntervalSince(started)
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        if let coach = Settings.coach {
            coaching = Task { await coachLoop(coach) }
        }
    }

    func stopRecording() async {
        phase = .finishing
        ticker?.cancel()
        coaching?.cancel()
        capture.setAudioHandler(nil)
        await transcriber?.finish()
        transcriber = nil
        // Let the last finalized words land before saving.
        await Task.yield()
        liveText = ""

        takeURL = await capture.stopRecording()
        capture.stop()
        if let takeURL {
            let take = Take(brief: brief, outline: outline, segments: segments, beatMarks: beatMarks, duration: elapsed)
            try? JSONEncoder().encode(take).write(to: takeURL.deletingPathExtension().appendingPathExtension("json"))
        } else {
            message = "The video couldn't be saved."
        }
        phase = .review
    }

    /// Manual override: move the prompter to the next beat.
    func nextBeat() {
        guard beatIndex + 1 < outline.beats.count else { return }
        showBeat(beatIndex + 1)
    }

    func reset() {
        capture.stop()
        takeURL = nil
        message = nil
        phase = .setup
    }

    private func showBeat(_ index: Int) {
        beatIndex = index
        donePoints = []
        note = nil
        let beat = outline.beats.indices.contains(index) ? outline.beats[index] : nil
        cue = beat?.points.first ?? beat?.title ?? ""
        if phase == .recording {
            beatMarks.append(BeatMark(beat: index, time: elapsed))
        }
    }

    /// Asks the coach for an update every few seconds, but only when something new was said.
    private func coachLoop(_ coach: Coach) async {
        var lastHeard: String?
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(5))
            // Include the sentence still being spoken; finalized text lags by about a sentence.
            let heard = (transcript + " " + liveText).trimmingCharacters(in: .whitespaces)
            guard !Task.isCancelled, heard != lastHeard else { continue }
            lastHeard = heard
            let frame = Settings.visualFeedback ? capture.snapshotJPEG() : nil
            do {
                let update = try await coach.update(
                    brief: brief, outline: outline, currentBeat: beatIndex,
                    transcript: heard, elapsed: elapsed, wordsPerMinute: wordsPerMinute, frame: frame
                )
                guard !Task.isCancelled else { return }
                apply(update)
            } catch {
                // A missed update isn't worth interrupting the take; the next tick tries again.
            }
        }
    }

    private func apply(_ update: CoachUpdate) {
        if update.beat != beatIndex, outline.beats.indices.contains(update.beat) {
            showBeat(update.beat)
        }
        donePoints = Set(update.done ?? [])
        cue = update.cue
        note = update.note
    }

    private static var takesFolder: URL {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Takes")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
