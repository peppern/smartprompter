import Foundation
import Testing
@testable import SmartPrompterCore

@Test func localOutlineSplitsBriefIntoBeats() {
    let outline = Outline.local(from: "Why we built it. How it works!\nWhat's next")
    #expect(outline.beats.map(\.title) == ["Why we built it", "How it works", "What's next"])
}

@Test func wordsPerMinuteUsesRecentSegmentsOnly() {
    let segments = [
        TranscriptSegment(text: "old words that should not count", start: 0, end: 5),
        TranscriptSegment(text: "one two three four five six seven eight nine ten", start: 60, end: 65),
        TranscriptSegment(text: "one two three four five six seven eight nine ten", start: 65, end: 70),
    ]
    #expect(Delivery.wordsPerMinute(segments, now: 70) == 120)
    #expect(Delivery.wordsPerMinute(Array(segments.prefix(1)), now: 70) == nil)
}

@Test func pacerAsksAfterSentencesAndOnceWhenTheSpeakerStalls() {
    var pacer = CoachPacer()
    let long = "So here's the thing. Yes. And then we"
    // (heard, finished sentences, clock) in order, and whether each should trigger an ask.
    let steps: [(String, Int, Double, Bool)] = [
        ("", 0, 1, false),
        ("So here's", 0, 2, false),
        ("So here's the thing.", 1, 3, true),            // a finished sentence triggers straight away
        ("So here's the thing. Yes.", 2, 4, false),      // the next waits two seconds after the last ask
        ("So here's the thing. Yes.", 2, 5, true),
        ("So here's the thing. Yes. And then", 2, 7, false),
        (long, 2, 9, true),                              // a long unfinished sentence: every four seconds
        (long, 2, 12, false),
        (long, 2, 13, true),                             // four quiet seconds: one ask about the stall
        (long, 2, 20, false),                            // then nothing until they speak again
    ]
    for (heard, sentences, now, expected) in steps {
        let asked = pacer.shouldAsk(heard: heard, sentences: sentences, now: now)
        #expect(asked == expected, "at \(now)s")
    }
    #expect(pacer.silence(now: 12) == nil)
    #expect(pacer.silence(now: 13) == 4)
}

@Test func pacerAsksWhenNothingIsSaidAtTheStart() {
    var pacer = CoachPacer()
    let early = pacer.shouldAsk(heard: "", sentences: 0, now: 3.5)
    let later = pacer.shouldAsk(heard: "", sentences: 0, now: 4)
    #expect(!early && later)
}

@Test func requestCarriesTokenAndBody() throws {
    let coach = Coach(server: URL(string: "http://mac.example:8788")!, token: "t")
    let request = try coach.request("v1/plan", ["brief": Brief(context: "Launch", targetMinutes: 3)], timeout: 5)
    #expect(request.url?.absoluteString == "http://mac.example:8788/v1/plan")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer t")
    let body = try JSONDecoder().decode([String: Brief].self, from: request.httpBody!)
    #expect(body["brief"] == Brief(context: "Launch", targetMinutes: 3))
}

@Test func decodesServerCoachUpdate() throws {
    let data = Data(#"{"beat":1,"done":[0],"cue":"Explain the pricing","note":null}"#.utf8)
    let update = try JSONDecoder().decode(CoachUpdate.self, from: data)
    #expect(update == CoachUpdate(beat: 1, done: [0], cue: "Explain the pricing", note: nil))
}

@Test func decodesServerEditPlan() throws {
    let data = Data(#"{"keep":[{"start":0,"end":4.2},{"start":6.5,"end":12}],"summary":"Cut a false start."}"#.utf8)
    let plan = try JSONDecoder().decode(EditPlan.self, from: data)
    #expect(plan == EditPlan(keep: [TimeSpan(start: 0, end: 4.2), TimeSpan(start: 6.5, end: 12)], summary: "Cut a false start."))
    #expect(abs(plan.keptDuration - 9.7) < 0.001)
}

@Test func passagesSplitAtCutsAndSentenceEndsAndRoundTripToRuns() {
    let words = ["Um,", "hello", "there.", "This", "is", "it."].enumerated().map { TranscriptWord(text: $1, start: Double($0), end: Double($0) + 0.5) }
    var kept = Cuts.kept(count: words.count, runs: [[1, 5], [9, 12]])
    #expect(kept == [false, true, true, true, true, true])
    #expect(Cuts.passages(words, kept: kept) == [
        Passage(words: 0..<1, kept: false), Passage(words: 1..<3, kept: true), Passage(words: 3..<6, kept: true),
    ])
    kept[3] = false
    #expect(Cuts.runs(kept) == [[1, 2], [4, 5]])
    #expect(Cuts.kept(count: 0, runs: [[0, 3]]).isEmpty)
}

@Test func voiceCommandsMustBeTheWholeLastSentence() {
    #expect(VoiceCommand(heard: "Start recording.") == .start)
    #expect(VoiceCommand(heard: "That's the whole idea. Stop recording") == .stop)
    #expect(VoiceCommand(heard: "It listens as you, um. Redo that!") == .redo)
    #expect(VoiceCommand(heard: "You can tap to stop recording.") == nil)
    #expect(VoiceCommand(heard: "Stop recording. And then") == nil)
    #expect(VoiceCommand(heard: "") == nil)
}
