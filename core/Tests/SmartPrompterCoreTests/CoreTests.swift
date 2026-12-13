import Foundation
import Testing
@testable import SmartPrompterCore

@Test func localOutlineSplitsBriefIntoBeats() {
    let outline = Outline.local(from: "Why we built it. How it works!\nWhat's next")
    #expect(outline.beats.map(\.title) == ["Why we built it", "How it works", "What's next"])
}

@Test func decodesJSONWrappedInProseAndFences() throws {
    let reply = "Sure:\n```json\n{\"beat\": 1, \"done\": [0], \"cue\": \"Explain the pricing\", \"note\": null}\n```"
    let update: CoachUpdate = try Coach.decode(reply)
    #expect(update == CoachUpdate(beat: 1, done: [0], cue: "Explain the pricing", note: nil))
}

@Test func decodeRejectsReplyWithoutJSON() {
    #expect(throws: (any Error).self) {
        let _: CoachUpdate = try Coach.decode("I can't help with that.")
    }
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

@Test func updatePromptListsOutlineTimingAndTranscript() {
    let prompt = Coach.updatePrompt(
        brief: Brief(context: "Launch video", targetMinutes: 2),
        outline: Outline(beats: [Beat(title: "Hook", points: ["The problem"])]),
        currentBeat: 0, transcript: "So here's the thing", elapsed: 75, wordsPerMinute: 150, hasFrame: false
    )
    #expect(prompt.contains("Beat 0: Hook"))
    #expect(prompt.contains("  0. The problem"))
    #expect(prompt.contains("Elapsed 1:15 of a 2:00 target"))
    #expect(prompt.contains("150 words per minute"))
    #expect(prompt.hasSuffix("So here's the thing"))
}

@Test func requestTargetsChatCompletionsWithImage() throws {
    let client = LLMClient(baseURL: Provider.openRouter.baseURL, apiKey: "k", model: "m")
    let request = try client.request(system: "s", user: "u", jpeg: Data([1, 2, 3]))
    #expect(request.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer k")
    let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
    let messages = body["messages"] as! [[String: Any]]
    let content = messages[1]["content"] as! [[String: Any]]
    #expect(content.count == 2)
    #expect((content[1]["image_url"] as! [String: String])["url"] == "data:image/jpeg;base64,AQID")
}

@Test func parsesChatCompletionContent() throws {
    let data = Data(#"{"choices":[{"message":{"role":"assistant","content":"hi"}}]}"#.utf8)
    #expect(try LLMClient.content(from: data) == "hi")
}
