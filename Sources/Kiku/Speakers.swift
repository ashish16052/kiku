import Foundation

enum Speaker: String {
    case me = "Me"
    case others = "Others"
}

/// Tells you apart from everyone else on a call by when the system track carries sound.
/// The microphone isn't consulted: on speakers it also hears the call, sometimes louder than
/// the system track itself, so comparing the two levels would label everything "Me".
struct SystemActivity {
    private static let frame = Int(Transcriber.sampleRate / 50) // 20 ms
    /// One entry per frame: is someone on the call speaking?
    private let active: [Bool]

    /// `samples` is the system track at `Transcriber.sampleRate`, aligned with the recording's start.
    init(_ samples: [Float]) {
        let power = stride(from: 0, to: samples.count, by: Self.frame).map { start -> Float in
            let end = min(start + Self.frame, samples.count)
            return samples[start ..< end].reduce(0) { $0 + $1 * $1 } / Float(end - start)
        }
        // "Loud" is the level held for 2 s in total, so a stray notification sound doesn't set it
        // and neither does how much of the call the others spend talking.
        let loudFrames = 100
        let sorted = power.sorted(by: >)
        let loud = sorted.count >= loudFrames ? sorted[loudFrames - 1] : 0
        guard loud > 1e-6 else { // below −60 dBFS: nothing was playing, e.g. an in-person meeting
            active = []
            return
        }
        // Within 25 dB of loud and at least 6 dB above the quietest tenth, i.e. the line's background noise.
        let threshold = max(loud * 0.00316, sorted[sorted.count * 9 / 10] * 4)
        var active = [Bool](repeating: false, count: power.count)
        for i in power.indices where power[i] > threshold {
            for j in max(0, i - 3) ... min(power.count - 1, i + 3) { active[j] = true } // bridge gaps between sounds
        }
        self.active = active
    }

    /// Labels each segment, or none if nobody spoke on the system track (an in-person meeting).
    func label(_ segments: [Segment]) -> [Segment] {
        var labelled = segments
        for i in labelled.indices { labelled[i].speaker = speaker(of: labelled[i]) }
        return labelled.contains { $0.speaker == .others } ? labelled : segments
    }

    private func speaker(of segment: Segment) -> Speaker {
        var total = 0, others = 0
        for part in segment.speech {
            let first = Int(part.lowerBound * 50)
            let last = max(first + 1, Int(part.upperBound * 50))
            total += last - first
            others += (first ..< last).count { $0 < active.count && active[$0] }
        }
        return others * 2 >= total ? .others : .me
    }
}
