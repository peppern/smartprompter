/// Decides when the live coach should be asked for an update: soon after each finished sentence,
/// every few seconds while a long sentence is still being spoken, and once when the speaker goes quiet.
public struct CoachPacer {
    /// Seconds without a new word before the speaker counts as stalled.
    public static let stall = 4.0

    private var lastHeard = ""
    private var lastChange = 0.0
    private var lastAsk = 0.0
    private var askedHeard = ""
    private var askedSentences = 0
    private var askedAboutStall = false

    public init() {}

    /// Call a few times a second with everything heard so far, the number of finished sentences, and the take's clock.
    public mutating func shouldAsk(heard: String, sentences: Int, now: Double) -> Bool {
        if heard != lastHeard {
            lastHeard = heard
            lastChange = now
            askedAboutStall = false
        }
        let sinceAsk = now - lastAsk
        let stalled = now - lastChange >= Self.stall && !askedAboutStall
        guard (sentences > askedSentences && sinceAsk >= 2) || (heard != askedHeard && sinceAsk >= 4) || stalled else {
            return false
        }
        if stalled { askedAboutStall = true }
        lastAsk = now
        askedHeard = heard
        askedSentences = sentences
        return true
    }

    /// How long the speaker has been quiet, once it's long enough to count as a stall.
    public func silence(now: Double) -> Double? {
        now - lastChange >= Self.stall ? now - lastChange : nil
    }
}
