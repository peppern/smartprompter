import Foundation

/// The sound of a recording in 10 ms frames: where it is quiet enough to cut, and how loud it is.
struct AudioEnvelope: Equatable {
    static let frameDuration = 0.01
    /// K-weighted mean square of each frame, the measure BS.1770 loudness is built on.
    var power: [Float]
    /// Largest absolute sample in each frame.
    var peak: [Float]

    /// Integrated loudness of `ranges` in LUFS, gated as BS.1770 does (400 ms blocks every 100 ms, −70 LUFS absolute
    /// and −10 LU relative gates), or nil when nothing in them is louder than the absolute gate.
    func loudness(in ranges: [TimeSpan]) -> Double? {
        var blocks: [Double] = []
        for frames in ranges.map(self.frames) where !frames.isEmpty {
            let length = min(40, frames.count)
            for start in stride(from: frames.lowerBound, through: frames.upperBound - length, by: 10) {
                blocks.append(power[start..<start + length].reduce(0) { $0 + Double($1) } / Double(length))
            }
        }
        func lufs(_ power: Double) -> Double { -0.691 + 10 * log10(power) }
        func mean(_ values: [Double]) -> Double { values.reduce(0, +) / Double(values.count) }
        let audible = blocks.filter { lufs($0) > -70 }
        guard !audible.isEmpty else { return nil }
        let gate = lufs(mean(audible)) - 10
        return lufs(mean(audible.filter { lufs($0) > gate }))
    }

    /// Largest absolute sample in `ranges`.
    func peak(in ranges: [TimeSpan]) -> Float {
        ranges.map(frames).flatMap { peak[$0] }.max() ?? 0
    }

    private func frames(_ range: TimeSpan) -> Range<Int> {
        let start = min(power.count, max(0, Int((range.start / Self.frameDuration).rounded())))
        return start..<max(start, min(power.count, Int((range.end / Self.frameDuration).rounded())))
    }
}

/// Builds an `AudioEnvelope` from 48 kHz mono samples.
struct LevelMeter {
    private(set) var envelope = AudioEnvelope(power: [], peak: [])
    /// Samples taken in so far.
    private(set) var count = 0
    // BS.1770 K-weighting at 48 kHz: a high shelf, then a high pass.
    private var shelf = Biquad(b: (1.53512485958697, -2.69169618940638, 1.19839281085285), a: (-1.69065929318241, 0.73248077421585))
    private var highPass = Biquad(b: (1, -2, 1), a: (-1.99004745483398, 0.99007225036621))
    private var sum = 0.0, top: Float = 0

    mutating func append(_ samples: some Collection<Float>) {
        for sample in samples {
            let weighted = highPass.process(shelf.process(Double(sample)))
            sum += weighted * weighted
            top = max(top, abs(sample))
            count += 1
            if count % 480 == 0 {
                envelope.power.append(Float(sum / 480))
                envelope.peak.append(top)
                sum = 0
                top = 0
            }
        }
    }
}

private struct Biquad {
    var b: (Double, Double, Double)
    var a: (Double, Double)
    var z = (0.0, 0.0)

    mutating func process(_ x: Double) -> Double {
        let y = b.0 * x + z.0
        z = (b.1 * x - a.0 * y + z.1, b.2 * x - a.1 * y)
        return y
    }
}

/// The pure decisions behind a finished video: where exactly to cut, when captions show, how loud to play.
enum Polish {
    /// Loudness the finished video aims for, in LUFS; about what social apps play speech at.
    static let targetLoudness = -16.0
    /// Highest sample peak allowed after the gain, in dBFS; a little under −1 so AAC encoding stays clear of clipping.
    static let peakCeiling = -1.5
    /// Most the gain may boost, in dB, so a near-silent take isn't turned into loud hiss.
    static let maxBoost = 15.0
    /// Length of the fade at each join, and at the very start and end, in seconds.
    static let joinFade = 0.02
    static let endFade = 0.05

    /// Moves each boundary of `ranges` into the quiet within `window` seconds, so a cut lands in a gap rather than on a
    /// consonant or a breath: to the frame nearest the boundary among those within 3 dB of the quietest, so cuts move
    /// only as far as they need to and pauses don't grow. Boundaries never cross into a neighbouring range or past the
    /// file, and no range is shortened below `shortest` seconds.
    static func snap(_ ranges: [TimeSpan], power: [Float], duration: Double, window: Double = 0.12, shortest: Double = 0.2) -> [TimeSpan] {
        var snapped: [TimeSpan] = []
        for (index, range) in ranges.enumerated() {
            let previous = snapped.last?.end ?? 0
            let next = index + 1 < ranges.count ? min(duration, ranges[index + 1].start) : duration
            let keep = min(shortest, range.end - range.start)
            let start = quietest(near: range.start, from: max(previous, range.start - window), to: min(range.start + window, range.end - keep), power)
            let end = quietest(near: range.end, from: max(start + keep, range.end - window), to: min(next, range.end + window), power)
            snapped.append(TimeSpan(start: start, end: end))
        }
        return snapped
    }

    private static func quietest(near time: Double, from lower: Double, to upper: Double, _ power: [Float]) -> Double {
        let frame = AudioEnvelope.frameDuration
        let first = max(0, Int((lower / frame).rounded(.down))), last = min(power.count, Int((upper / frame).rounded(.up)))
        let fallback = min(max(time, lower), upper)
        guard lower < upper, first < last, let floor = power[first..<last].min() else { return fallback }
        // A boundary already in quiet stays exactly where it is.
        let quiet = (first..<last).filter { power[$0] <= floor * 2 }.map {
            min(max($0 == Int(time / frame) ? time : (Double($0) + 0.5) * frame, lower), upper)
        }
        return quiet.min { abs($0 - time) < abs($1 - time) } ?? fallback
    }

    /// Where each kept range begins in the edited video, followed by the edited video's length.
    static func joins(_ ranges: [TimeSpan]) -> [Double] {
        ranges.reduce(into: [0]) { $0.append($0.last! + $1.end - $1.start) }
    }

    /// `captions` moved onto the edited timeline of `ranges`, in order and never overlapping. One may run across a cut; one wholly inside a cut is dropped.
    static func captions(_ captions: [Caption], keeping ranges: [TimeSpan]) -> [Caption] {
        let starts = joins(ranges)
        var placed: [Caption] = []
        // A time inside a cut lands on the join: a caption's start moves forward to it, its end back to it.
        func place(_ time: Double) -> Double {
            guard let index = ranges.lastIndex(where: { $0.start <= time }) else { return 0 }
            return starts[index] + min(time, ranges[index].end) - ranges[index].start
        }
        for caption in captions {
            placed.append(Caption(start: place(caption.start), end: place(caption.end), text: caption.text))
        }
        placed.sort { $0.start < $1.start }
        for index in placed.indices.dropLast() {
            placed[index].end = min(placed[index].end, placed[index + 1].start)
        }
        return placed.filter { $0.end > $0.start }
    }

    /// The one overall gain, as a factor, that brings `loudness` (LUFS) to the target without pushing `peak` over the ceiling
    /// or boosting by more than the cap. Silence (nil loudness) is left alone.
    static func gain(loudness: Double?, peak: Float) -> Float {
        guard let loudness else { return 1 }
        let headroom = peak > 0 ? peakCeiling - 20 * log10(Double(peak)) : maxBoost
        return Float(pow(10, min(targetLoudness - loudness, headroom, maxBoost) / 20))
    }

    /// Fade factor at `time` in the edited video, ramping linearly to silence at each join and at the start and end.
    static func fade(at time: Double, joins: [Double]) -> Float {
        guard let total = joins.last else { return 1 }
        var level = min(1, time / endFade, (total - time) / endFade)
        for join in joins.dropFirst().dropLast() where abs(time - join) < joinFade {
            level = min(level, abs(time - join) / joinFade)
        }
        return Float(max(0, level))
    }
}
