import AVFoundation
import Observation
import Photos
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
    /// The finished video, made from the take in the background after review opens.
    var editing = Editing.idle
    /// The finished video, named after its title when it has one.
    var editedURL: URL?
    /// What the edit took out, or that nothing needed cutting.
    var editSummary: String?
    /// The title and description to post the finished video with; empty if the server wrote none.
    var editTitle = ""
    var editDescription = ""
    var editedLength: Double = 0
    var removedLength: Double = 0
    var savedToPhotos = false
    /// Every word of the take, and whether each is in the finished video. The speaker changes `kept` in review.
    var words: [TranscriptWord] = []
    var kept: [Bool] = []
    /// Counts renders, so the player reloads a finished video that changed in place.
    var editVersion = 0

    let capture = CaptureEngine()
    private var transcriber: LiveTranscriber?
    private var beatMarks: [BeatMark] = []
    private var ticker: Task<Void, Never>?
    private var coaching: Task<Void, Never>?
    private var editTask: Task<Void, Never>?
    private var take: Take?
    private var editPlan: EditPlan?
    private var command: Task<Void, Never>?

    var transcript: String { segments.map(\.text).joined(separator: " ") }
    var wordsPerMinute: Int? { Delivery.wordsPerMinute(segments, now: elapsed) }
    /// Whether spoken commands are being listened for.
    var hearsCommands: Bool { Settings.voiceControl && transcriber != nil }
    /// Whether the speaker has changed what's kept since the finished video was made.
    var hasChanges: Bool { editPlan.map { Cuts.runs(kept) != $0.runs } ?? false }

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
        if Settings.voiceControl { try? await listen() }
        phase = .ready
    }

    /// Starts transcribing the microphone into `segments` and `liveText`.
    private func listen() async throws {
        let transcriber = LiveTranscriber()
        transcriber.onUpdate = { [weak self] segment, live in
            Task { @MainActor in
                if let segment { self?.segments.append(segment) }
                self?.liveText = live
                self?.hearCommand()
            }
        }
        try await transcriber.start()
        capture.setAudioHandler { transcriber.append($0) }
        self.transcriber = transcriber
    }

    /// Stops transcribing and forgets what was heard.
    private func stopListening() async {
        command?.cancel()
        capture.setAudioHandler(nil)
        await transcriber?.finish()
        transcriber = nil
        await Task.yield()
        segments = []
        liveText = ""
    }

    /// Acts on a spoken command once the speaker has paused after it; "stop recording your screen" carries on and is ignored.
    private func hearCommand() {
        command?.cancel()
        guard Settings.voiceControl, let heard = VoiceCommand(heard: transcript + " " + liveText) else { return }
        command = Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            // Run apart from this task, which the next thing heard cancels.
            Task {
                switch (heard, phase) {
                case (.start, .ready): await startRecording()
                case (.stop, .recording): await stopRecording()
                case (.redo, .recording): note = "Take it again"
                default: break
                }
            }
        }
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
        // The take gets its own transcriber, so its clock starts with the take.
        await stopListening()
        elapsed = 0
        beatMarks = [BeatMark(beat: 0, time: 0)]
        showBeat(0)
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["DEMO_COACH"] != nil { showDemoCoach() }
        #endif

        do {
            try await listen()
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
        command?.cancel()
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
            self.take = take
            words = segments.flatMap(\.words)
            if let coach = Settings.coach, !words.isEmpty {
                editing = .working
                editTask = Task { await edit(take, at: takeURL, coach: coach) }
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

    /// Asks the server for an edit plan and renders the finished video from it next to the original, which is left as it was.
    /// With `runs`, the speaker's own choice of words replaces the server's.
    /// Failure leaves the take as it was; nothing here interrupts review.
    private func edit(_ take: Take, at url: URL, coach: Coach, runs: [[Int]]? = nil) async {
        do {
            let duration = try await AVURLAsset(url: url).load(.duration).seconds
            let plan = if let runs, let editPlan {
                try await coach.recut(editPlan, runs: runs, words: words, duration: duration)
            } else {
                try await coach.edit(brief: take.brief, outline: take.outline, words: words, duration: duration)
            }
            try Task.checkCancellation()
            var edited = take
            edited.edit = plan
            Self.save(edited, for: url)
            let name = url.deletingPathExtension().lastPathComponent + "-edit.mov"
            let finished = url.deletingLastPathComponent().appendingPathComponent(name)
            try await TakeEditor.export(url, plan: plan, captions: Settings.captions, to: finished)
            try Task.checkCancellation()
            editedLength = try await AVURLAsset(url: finished).load(.duration).seconds
            removedLength = max(0, duration - editedLength)
            editSummary = runs != nil ? "Updated with your changes." : removedLength >= 0.5 ? plan.summary : "Nothing needed cutting."
            editTitle = plan.title
            editDescription = plan.description
            editedURL = Self.link(to: finished, named: plan.title)
            editPlan = plan
            kept = Cuts.kept(count: words.count, runs: plan.runs)
            editVersion += 1
            savedToPhotos = false
            editing = .done
        } catch {
            guard !Task.isCancelled else { return }
            if runs != nil { message = "Couldn't update the video. \(error.localizedDescription)" }
            editing = runs != nil ? .done : .failed
        }
    }

    /// Cuts a passage of the transcript, or puts it back. Nothing renders until `applyChanges`.
    func toggle(_ passage: Passage) {
        for index in passage.words { kept[index] = !passage.kept }
    }

    /// Renders the finished video again from the speaker's choice of passages.
    func applyChanges() {
        guard let take, let takeURL, let coach = Settings.coach, editing == .done else { return }
        message = nil
        editing = .working
        editTask = Task { await edit(take, at: takeURL, coach: coach, runs: Cuts.runs(kept)) }
    }

    /// Adds the finished video to Photos, asking for add-only access the first time.
    func saveToPhotos() async {
        guard let editedURL else { return }
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else {
            message = "SmartPrompter needs permission to add to Photos. Turn it on in the Settings app."
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: editedURL)
            }
            savedToPhotos = true
        } catch {
            message = "Couldn't save to Photos. \(error.localizedDescription)"
        }
    }

    /// Manual override: move the prompter to the next beat.
    func nextBeat() {
        guard beatIndex + 1 < outline.beats.count else { return }
        showBeat(beatIndex + 1)
    }

    func reset() {
        Task { [transcriber] in await transcriber?.finish() }
        transcriber = nil
        command?.cancel()
        capture.setAudioHandler(nil)
        liveText = ""
        capture.stop()
        editTask?.cancel()
        editTask = nil
        editPlan = nil
        take = nil
        words = []
        kept = []
        editing = .idle
        editedURL = nil
        editSummary = nil
        editTitle = ""
        editDescription = ""
        savedToPhotos = false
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

    /// A hard link to `url` called `title`, so what is shared or saved has a readable name; `url` itself if there's no title.
    private static func link(to url: URL, named title: String) -> URL {
        let name = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return url }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(url.deletingPathExtension().lastPathComponent)
        let link = folder.appendingPathComponent(name + ".mov")
        do {
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.linkItem(at: url, to: link)
            return link
        } catch {
            return url
        }
    }

    private static var takesFolder: URL {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Takes")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
