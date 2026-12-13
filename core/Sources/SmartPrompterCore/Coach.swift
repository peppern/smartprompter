import Foundation

/// Plans the outline before recording and steers the prompter during it.
public struct Coach: Sendable {
    public var llm: LLMClient

    public init(llm: LLMClient) {
        self.llm = llm
    }

    public func plan(_ brief: Brief) async throws -> Outline {
        let system = """
        You are a director helping someone record a short talking-head video. Turn their brief into an \
        outline they can speak from without a script.
        Return only JSON: {"beats":[{"title":"2-5 words","points":["short talking point"]}]}
        Use 3-6 beats with 1-4 points each, in the order they should be spoken, sized for a \
        \(brief.targetMinutes)-minute video. Open with a hook and end with a clear close. Points are \
        reminders of what to say (at most 8 words each), not sentences to read aloud.
        """
        let outline: Outline = try Self.decode(try await llm.complete(system: system, user: brief.context))
        guard !outline.beats.isEmpty else { throw LLMError(errorDescription: "The model returned an empty outline.") }
        return outline
    }

    public func update(
        brief: Brief,
        outline: Outline,
        currentBeat: Int,
        transcript: String,
        elapsed: Double,
        wordsPerMinute: Int?,
        frame: Data?
    ) async throws -> CoachUpdate {
        let system = """
        You are a live teleprompter coach. The speaker is recording right now and can only glance at the \
        screen, so be extremely brief.
        Return only JSON: {"beat": <index of the beat the speaker is on now>, "done": [<indices of points \
        in that beat already covered>], "cue": "<at most 10 words: what to say next>", "note": "<at most 6 \
        words of delivery feedback, or null>"}
        Move to the next beat only when the current one is covered or the speaker has clearly moved on. \
        Give a note only when it matters: pace, rambling, running long, eye contact, framing, lighting. \
        When everything is covered, cue them to wrap up.
        """
        let user = Self.updatePrompt(
            brief: brief, outline: outline, currentBeat: currentBeat,
            transcript: transcript, elapsed: elapsed, wordsPerMinute: wordsPerMinute, hasFrame: frame != nil
        )
        return try Self.decode(try await llm.complete(system: system, user: user, jpeg: frame))
    }

    static func updatePrompt(
        brief: Brief, outline: Outline, currentBeat: Int,
        transcript: String, elapsed: Double, wordsPerMinute: Int?, hasFrame: Bool
    ) -> String {
        var lines = ["Brief: \(brief.context)", "", "Outline:"]
        for (index, beat) in outline.beats.enumerated() {
            lines.append("Beat \(index): \(beat.title)")
            for (pointIndex, point) in beat.points.enumerated() {
                lines.append("  \(pointIndex). \(point)")
            }
        }
        lines.append("")
        lines.append("Elapsed \(clock(elapsed)) of a \(brief.targetMinutes):00 target. Last known beat: \(currentBeat).")
        if let wordsPerMinute {
            lines.append("Pace: \(wordsPerMinute) words per minute.")
        }
        if hasFrame {
            lines.append("The attached image is the current camera frame.")
        }
        lines.append("")
        lines.append("Transcript so far (most recent last):")
        lines.append(transcript.isEmpty ? "(nothing said yet)" : String(transcript.suffix(2000)))
        return lines.joined(separator: "\n")
    }

    static func clock(_ seconds: Double) -> String {
        let total = Int(seconds)
        return "\(total / 60):" + String(format: "%02d", total % 60)
    }

    /// Decodes the JSON object in a model reply, ignoring any prose or code fences around it.
    static func decode<T: Decodable>(_ reply: String) throws -> T {
        guard let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end else {
            throw LLMError(errorDescription: "The model did not return JSON.")
        }
        return try JSONDecoder().decode(T.self, from: Data(reply[start...end].utf8))
    }
}
