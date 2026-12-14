import Foundation

/// A stretch of the transcript that is kept or cut as one: the unit the speaker taps in review.
public struct Passage: Equatable, Sendable {
    public var words: Range<Int>
    public var kept: Bool
}

/// The speaker's view of an edit: which words of the take are in the finished video.
public enum Cuts {
    /// One flag per word from the edit plan's inclusive index ranges.
    public static func kept(count: Int, runs: [[Int]]) -> [Bool] {
        var kept = Array(repeating: false, count: count)
        for run in runs where run.count == 2 {
            for index in kept.indices where index >= run[0] && index <= run[1] { kept[index] = true }
        }
        return kept
    }

    /// The inclusive index ranges of the kept words.
    public static func runs(_ kept: [Bool]) -> [[Int]] {
        var runs: [[Int]] = []
        for (index, isKept) in kept.enumerated() where isKept {
            if let last = runs.last, last[1] == index - 1 { runs[runs.count - 1][1] = index } else { runs.append([index, index]) }
        }
        return runs
    }

    /// Splits the transcript where it changes between kept and cut, and at the end of each sentence.
    public static func passages(_ words: [TranscriptWord], kept: [Bool]) -> [Passage] {
        var passages: [Passage] = []
        for index in words.indices {
            let endsSentence = index > 0 && [".", "?", "!"].contains(words[index - 1].text.suffix(1))
            if let last = passages.last, last.kept == kept[index], !endsSentence {
                passages[passages.count - 1].words = last.words.lowerBound..<index + 1
            } else {
                passages.append(Passage(words: index..<index + 1, kept: kept[index]))
            }
        }
        return passages
    }
}

/// Something the speaker can say to run the recording without touching the phone.
public enum VoiceCommand: Equatable, Sendable {
    case start, stop, redo

    private static let phrases: [(String, VoiceCommand)] = [
        ("start recording", .start), ("stop recording", .stop), ("redo that", .redo),
    ]

    /// The command, if the last sentence heard is exactly one. A command inside a longer sentence ("tap to stop recording") is speech, not a command.
    public init?(heard: String) {
        let sentence = heard.split(whereSeparator: { ".?!".contains($0) }).last ?? ""
        let said = sentence.lowercased().filter { $0.isLetter || $0 == " " }.split(separator: " ").joined(separator: " ")
        guard let match = Self.phrases.first(where: { $0.0 == said }) else { return nil }
        self = match.1
    }
}
