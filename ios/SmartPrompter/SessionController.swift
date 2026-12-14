import AVFoundation
import Observation
import SmartPrompterCore

/// Drives one session from brief to review and owns everything the screens show.
@MainActor @Observable
final class SessionController {
    enum Phase { case setup, planning, ready, starting, recording, finishing, review }
    enum Editing { case idle, working, done, failed }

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
    /// The automatic edit of the finished take, made in the background after review opens.
    var editing = Editing.idle
    /// The edited video, when anything was cut.
    var editedURL: URL?
    /// What the edit took out, or that nothing needed cutting.
    var editSummary: String?
    var editedLength: Double = 0
    var removedLength: Double = 0

    let capture = CaptureEngine()
    private var transcriber: LiveTranscriber?
    private var beatMarks: [BeatMark] = []
    private var ticker: Task<Void, Never>?
    private var coaching: Task<Void, Never>?
    private var editTask: Task<Void, Never>?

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
    /// Fills the prompter with what a coached session looks like, to check the layout without a server.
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
        // Let the last finalized words land before saving.
        await Task.yield()
        liveText = ""

        let recorded = await capture.stopRecording()
        capture.stop()
        takeURL = recorded?.url
        // The transcriber's clock starts at the first audio it was fed, which comes a moment before the video's first frame.
        if let recorded, let heardFrom = transcriber?.startTime {
            let offset = (heardFrom - recorded.start).seconds
            segments = segments.map { $0.shifted(by: offset) }
        }
        transcriber = nil
        #if targetEnvironment(simulator)
        useDemoWords()
        #endif
        if let takeURL {
            let take = Take(brief: brief, outline: outline, segments: segments, beatMarks: beatMarks, duration: elapsed)
            Self.save(take, for: takeURL)
            let words = segments.flatMap(\.words)
            if let coach = Settings.coach, !words.isEmpty {
                editing = .working
                editTask = Task { await edit(take, at: takeURL, words: words, coach: coach) }
            }
        } else {
            message = "The video couldn't be saved."
        }
        phase = .review
    }

    #if targetEnvironment(simulator)
    /// Uses the words in the JSON file named by DEMO_WORDS as the take's transcript, since the simulator can't transcribe.
    private func useDemoWords() {
        guard let path = ProcessInfo.processInfo.environment["DEMO_WORDS"],
              let data = FileManager.default.contents(atPath: path),
              let words = try? JSONDecoder().decode([TranscriptWord].self, from: data),
              let first = words.first, let last = words.last
        else { return }
        segments = [TranscriptSegment(text: words.map(\.text).joined(separator: " "), start: first.start, end: last.end, words: words)]
    }
    #endif

    /// Asks the server for a cut list and, if it cuts anything, exports the edited video next to the original.
    /// Failure leaves the original as the take; nothing here interrupts review.
    private func edit(_ take: Take, at url: URL, words: [TranscriptWord], coach: Coach) async {
        do {
            let duration = try await AVURLAsset(url: url).load(.duration).seconds
            let plan = try await coach.edit(brief: take.brief, outline: take.outline, words: words, duration: duration)
            try Task.checkCancellation()
            var edited = take
            edited.edit = plan
            Self.save(edited, for: url)
            let removed = duration - plan.keptDuration
            if removed >= 0.5 {
                let name = url.deletingPathExtension().lastPathComponent + "-edit.mov"
                let editedURL = url.deletingLastPathComponent().appendingPathComponent(name)
                try await TakeEditor.export(url, keeping: plan.keep, to: editedURL)
                try Task.checkCancellation()
                self.editedURL = editedURL
                editedLength = plan.keptDuration
                removedLength = removed
                editSummary = plan.summary
            } else {
                editSummary = "Nothing needed cutting."
            }
            editing = .done
        } catch {
            if !Task.isCancelled { editing = .failed }
        }
    }

    /// Manual override: move the prompter to the next beat.
    func nextBeat() {
        guard beatIndex + 1 < outline.beats.count else { return }
        showBeat(beatIndex + 1)
    }

    func reset() {
        capture.stop()
        editTask?.cancel()
        editTask = nil
        editing = .idle
        editedURL = nil
        editSummary = nil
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

    /// Keeps the coach up to date with what is being said: after each sentence, during long ones, and when the speaker stalls.
    private func coachLoop(_ coach: Coach) async {
        var pacer = CoachPacer()
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
            // Include the sentence still being spoken; finalized text lags by about a sentence.
            let heard = (transcript + " " + liveText).trimmingCharacters(in: .whitespaces)
            guard !Task.isCancelled, pacer.shouldAsk(heard: heard, sentences: segments.count, now: elapsed) else { continue }
            let frame = Settings.visualFeedback ? capture.snapshotJPEG() : nil
            do {
                let update = try await coach.update(
                    brief: brief, outline: outline, currentBeat: beatIndex,
                    transcript: heard, elapsed: elapsed, wordsPerMinute: wordsPerMinute,
                    silence: pacer.silence(now: elapsed), cue: cue, frame: frame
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

    /// Writes the take's sidecar JSON next to its video.
    private static func save(_ take: Take, for url: URL) {
        try? JSONEncoder().encode(take).write(to: url.deletingPathExtension().appendingPathExtension("json"))
    }

    private static var takesFolder: URL {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Takes")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
