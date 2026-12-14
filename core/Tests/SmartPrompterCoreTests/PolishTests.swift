import Foundation
import Testing
@testable import SmartPrompterCore

private func same(_ a: [TimeSpan], _ b: [TimeSpan]) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { abs($0.start - $1.start) < 1e-9 && abs($0.end - $1.end) < 1e-9 }
}

/// Loud 10 ms frames for `seconds`, with quiet ones at the given times.
private func power(seconds: Double, quietAt times: [Double: Float] = [:]) -> [Float] {
    var power = [Float](repeating: 1, count: Int(seconds * 100))
    for (time, level) in times { power[Int((time * 100).rounded())] = level }
    return power
}

@Test func snappingMovesCutsIntoNearbyQuiet() {
    let quiet = power(seconds: 3, quietAt: [1.08: 0.001, 1.40: 0.001, 0.30: 0.001])
    let snapped = Polish.snap([TimeSpan(start: 0.5, end: 1.0), TimeSpan(start: 1.5, end: 2.5)], power: quiet, duration: 3)
    // 1.08 and 1.40 are within 120 ms; 0.30 is too far from 0.5, so that start (like the last end) stays put.
    #expect(same(snapped, [TimeSpan(start: 0.5, end: 1.085), TimeSpan(start: 1.405, end: 2.5)]), "\(snapped)")
}

@Test func snappingStopsAtTheFirstQuietFrame() {
    // A pause of near-equal quiet after the word: the cut goes to its start rather than its quietest frame, so the
    // pause doesn't grow. The stop inside the word, ten times louder than the pause, is passed over.
    var levels: [Double: Float] = [0.92: 0.01]
    for frame in 100..<112 { levels[Double(frame) / 100] = 0.001 }
    levels[1.10] = 0.0006
    let snapped = Polish.snap([TimeSpan(start: 0.2, end: 0.97)], power: power(seconds: 2, quietAt: levels), duration: 2)
    #expect(abs(snapped[0].end - 1.005) < 1e-9, "\(snapped)")
}

@Test func snappingNeverOverlapsShrinksOrLeavesTheFile() {
    // The quiet spot lies past the next range's start: the end may only reach that start.
    let between = power(seconds: 3, quietAt: [1.09: 0.001])
    let close = Polish.snap([TimeSpan(start: 0.5, end: 1.0), TimeSpan(start: 1.05, end: 2.0)], power: between, duration: 3)
    #expect(close[0].end <= close[1].start)
    #expect(close[0].end <= 1.05)

    // A 0.25 s range with quiet inside near both ends keeps at least 0.2 s.
    let squeeze = power(seconds: 3, quietAt: [1.04: 0.001, 1.2: 0.001])
    let short = Polish.snap([TimeSpan(start: 1.0, end: 1.25)], power: squeeze, duration: 3)
    #expect(abs(short[0].start - 1.045) < 1e-9)
    #expect(short[0].end - short[0].start >= 0.2 - 1e-9)

    // Quiet beyond either end of the file is out of reach.
    let edges = power(seconds: 2, quietAt: [0.0: 0.001, 1.99: 0.001])
    let whole = Polish.snap([TimeSpan(start: 0.05, end: 1.95)], power: edges, duration: 1.97)
    #expect(whole[0].start >= 0 && whole[0].end <= 1.97)
    #expect(abs(whole[0].start - 0.005) < 1e-9)
}

@Test func snappingLeavesEvenSoundAlone() {
    let flat = power(seconds: 3)
    let ranges = [TimeSpan(start: 0.52, end: 1.0), TimeSpan(start: 1.5, end: 2.5)]
    for (snapped, original) in zip(Polish.snap(ranges, power: flat, duration: 3), ranges) {
        #expect(snapped == original)
    }
}

@Test func captionsMoveOntoTheEditedTimeline() {
    let ranges = [TimeSpan(start: 1, end: 3), TimeSpan(start: 5, end: 6), TimeSpan(start: 8, end: 10), TimeSpan(start: 12, end: 14)]
    let captions = [
        Caption(start: 12.5, end: 13.5, text: "After three cuts"),
        Caption(start: 0.95, end: 2, text: "Starts a touch before its range"),
        Caption(start: 3.5, end: 4.5, text: "Cut out"),
        Caption(start: 8.2, end: 9.5, text: "Overlaps the next"),
        Caption(start: 9.4, end: 9.9, text: "Next"),
        Caption(start: 5.5, end: 8.1, text: "Runs across a cut"),
    ]
    let placed = Polish.captions(captions, keeping: ranges)
    let expected = [
        Caption(start: 0, end: 1, text: "Starts a touch before its range"),
        Caption(start: 2.5, end: 3.1, text: "Runs across a cut"),
        Caption(start: 3.2, end: 4.4, text: "Overlaps the next"),
        Caption(start: 4.4, end: 4.9, text: "Next"),
        Caption(start: 5.5, end: 6.5, text: "After three cuts"),
    ]
    #expect(placed.map(\.text) == expected.map(\.text))
    #expect(same(placed.map { TimeSpan(start: $0.start, end: $0.end) }, expected.map { TimeSpan(start: $0.start, end: $0.end) }), "\(placed)")
    #expect(Polish.joins(ranges) == [0, 2, 3, 5, 7])
}

@Test func gainAimsForTargetWithinPeakAndBoostLimits() {
    func db(_ gain: Float) -> Double { 20 * log10(Double(gain)) }
    #expect(abs(db(Polish.gain(loudness: -26, peak: 0.1)) - 10) < 0.01)      // simply up 10 dB to −16
    #expect(abs(db(Polish.gain(loudness: -30, peak: 0.5)) - 4.52) < 0.01)    // stopped where the peak reaches −1.5 dBFS
    #expect(abs(db(Polish.gain(loudness: -50, peak: 0.01)) - 15) < 0.01)     // boost capped
    #expect(abs(db(Polish.gain(loudness: -10, peak: 0.9)) + 6) < 0.01)       // too loud comes down
    #expect(Polish.gain(loudness: nil, peak: 0) == 1)                       // silence left alone
}

@Test func meterReadsLoudnessOfASine() {
    // A 997 Hz sine of amplitude 0.1 measures −23.0 LUFS under BS.1770.
    var meter = LevelMeter()
    meter.append((0..<96_000).map { Float(0.1 * sin(2 * Double.pi * 997 * Double($0) / 48_000)) })
    let envelope = meter.envelope
    #expect(envelope.power.count == 200)
    let loudness = try! #require(envelope.loudness(in: [TimeSpan(start: 0.2, end: 2)]))
    #expect(abs(loudness + 23.0) < 0.1, "\(loudness)")
    #expect(abs(envelope.peak(in: [TimeSpan(start: 0, end: 2)]) - 0.1) < 0.001)
    #expect(AudioEnvelope(power: [0, 0], peak: [0, 0]).loudness(in: [TimeSpan(start: 0, end: 0.02)]) == nil)
}

@Test func fadesDipAtJoinsAndEnds() {
    let joins = [0, 2, 3.0]
    #expect(Polish.fade(at: 0, joins: joins) == 0)
    #expect(Polish.fade(at: 1, joins: joins) == 1)
    #expect(Polish.fade(at: 2, joins: joins) == 0)
    #expect(abs(Polish.fade(at: 2.01, joins: joins) - 0.5) < 1e-4)
    #expect(Polish.fade(at: 2.03, joins: joins) == 1)
    #expect(Polish.fade(at: 3, joins: joins) == 0)
}

@Test func decodesPlanWithCaptionsAndOldPlansWithout() throws {
    let new = Data(#"{"keep":[{"start":1,"end":2}],"summary":"s","title":"T","description":"D","captions":[{"start":1.1,"end":1.9,"text":"It's here"}]}"#.utf8)
    let plan = try JSONDecoder().decode(EditPlan.self, from: new)
    #expect(plan.title == "T" && plan.description == "D" && plan.captions == [Caption(start: 1.1, end: 1.9, text: "It's here")])
    let old = try JSONDecoder().decode(EditPlan.self, from: Data(#"{"keep":[],"summary":"s"}"#.utf8))
    #expect(old == EditPlan(keep: [], summary: "s"))
    #expect(try JSONDecoder().decode(EditPlan.self, from: JSONEncoder().encode(plan)) == plan)
}
