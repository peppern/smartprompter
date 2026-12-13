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

/// A finalized piece of transcript, timed against the recording.
public struct TranscriptSegment: Codable, Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double

    public init(text: String, start: Double, end: Double) {
        self.text = text
        self.start = start
        self.end = end
    }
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
