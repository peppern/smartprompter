import Foundation

/// What the speaker told us before recording.
public struct Brief: Codable, Equatable, Sendable {
    public var context: String
    public var targetMinutes: Int

    public init(context: String = "", targetMinutes: Int = 2) {
        self.context = context
        self.targetMinutes = targetMinutes
    }
}

/// One section of the video, with reminders of what to say in it.
public struct Beat: Codable, Equatable, Sendable {
    public var title: String
    public var points: [String]

    public init(title: String, points: [String]) {
        self.title = title
        self.points = points
    }
}

public struct Outline: Codable, Equatable, Sendable {
    public var beats: [Beat]

    public init(beats: [Beat] = []) {
        self.beats = beats
    }

    /// Outline used when no LLM is available: one beat per line or sentence of the brief.
    public static func local(from context: String) -> Outline {
        let separators = CharacterSet(charactersIn: ".!?\n")
        let parts = context
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return Outline(beats: parts.map { Beat(title: $0, points: []) })
    }
}

/// One spoken word, in seconds from the start of the video file.
public struct TranscriptWord: Codable, Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double

    public init(text: String, start: Double, end: Double) {
        self.text = text
        self.start = start
        self.end = end
    }
}

/// A finalized piece of transcript, timed against the recording.
public struct TranscriptSegment: Codable, Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double
    public var words: [TranscriptWord]

    public init(text: String, start: Double, end: Double, words: [TranscriptWord] = []) {
        self.text = text
        self.start = start
        self.end = end
        self.words = words
    }

    /// The same segment with every time moved by `offset` seconds, none earlier than zero.
    public func shifted(by offset: Double) -> TranscriptSegment {
        func move(_ time: Double) -> Double { max(0, time + offset) }
        return TranscriptSegment(
            text: text, start: move(start), end: move(end),
            words: words.map { TranscriptWord(text: $0.text, start: move($0.start), end: move($0.end)) }
        )
    }
}

/// A stretch of the video, in seconds from its start.
public struct TimeSpan: Codable, Equatable, Sendable {
    public var start: Double
    public var end: Double

    public init(start: Double, end: Double) {
        self.start = start
        self.end = end
    }
}

/// A line of on-screen text, in seconds of the original video; it lies inside one kept stretch.
public struct Caption: Codable, Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var text: String

    public init(start: Double, end: Double, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

/// A caption spelling correction: the text shown for one word of the transcript.
public struct CaptionFix: Codable, Equatable, Sendable {
    public var index: Int
    public var text: String
}

/// The server's cut list for a take: the stretches to keep, and what was taken out.
public struct EditPlan: Codable, Equatable, Sendable {
    public var keep: [TimeSpan]
    public var summary: String
    public var title: String
    public var description: String
    public var captions: [Caption]
    /// The kept words, as inclusive ranges of indices into the take's words.
    public var runs: [[Int]] = []
    public var fixes: [CaptionFix] = []

    public init(keep: [TimeSpan], summary: String, title: String = "", description: String = "", captions: [Caption] = []) {
        self.keep = keep
        self.summary = summary
        self.title = title
        self.description = description
        self.captions = captions
    }

    /// Plans saved before titles and captions existed decode with them empty.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        keep = try values.decode([TimeSpan].self, forKey: .keep)
        summary = try values.decode(String.self, forKey: .summary)
        title = try values.decodeIfPresent(String.self, forKey: .title) ?? ""
        description = try values.decodeIfPresent(String.self, forKey: .description) ?? ""
        captions = try values.decodeIfPresent([Caption].self, forKey: .captions) ?? []
        runs = try values.decodeIfPresent([[Int]].self, forKey: .runs) ?? []
        fixes = try values.decodeIfPresent([CaptionFix].self, forKey: .fixes) ?? []
    }

    /// Length of the edited video.
    public var keptDuration: Double { keep.reduce(0) { $0 + $1.end - $1.start } }
}

/// What the coach wants the prompter to show now.
public struct CoachUpdate: Codable, Equatable, Sendable {
    /// Index of the beat the speaker is on.
    public var beat: Int
    /// Indices of the points in that beat already covered.
    public var done: [Int]?
    public var cue: String
    public var note: String?
}

/// When the speaker moved to a beat, in seconds from the start of the take.
public struct BeatMark: Codable, Equatable, Sendable {
    public var beat: Int
    public var time: Double

    public init(beat: Int, time: Double) {
        self.beat = beat
        self.time = time
    }
}

/// Sidecar saved next to each video; the raw material for editing later.
public struct Take: Codable, Sendable {
    public var brief: Brief
    public var outline: Outline
    public var segments: [TranscriptSegment]
    public var beatMarks: [BeatMark]
    public var duration: Double
    /// The automatic edit, once the server has made one.
    public var edit: EditPlan?

    public init(brief: Brief, outline: Outline, segments: [TranscriptSegment], beatMarks: [BeatMark], duration: Double) {
        self.brief = brief
        self.outline = outline
        self.segments = segments
        self.beatMarks = beatMarks
        self.duration = duration
    }
}

public enum Delivery {
    /// Speaking pace over the last `window` seconds of transcript, or nil when there is too little to judge.
    public static func wordsPerMinute(_ segments: [TranscriptSegment], now: Double, window: Double = 30) -> Int? {
        let recent = segments.filter { $0.end > now - window }
        guard let first = recent.first, let last = recent.last else { return nil }
        let span = last.end - first.start
        guard span >= 5 else { return nil }
        let words = recent.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
        return Int((Double(words) / span * 60).rounded())
    }
}
