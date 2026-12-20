import Foundation
import AVFoundation

/// A local, incremental nearest-neighbor classifier. Only save the numerical
/// context and chosen transition. Never keep track IDs, names or audio here.
struct Advisor {
    private struct Example: Codable {
        let tempoChange: Double?
        let energyChange: Double
        let style: Int

        init(_ from: Deck, _ to: Deck, style: Int) {
            let a = from.track.bpm * Double(from.speed.rate)
            let b = to.track.bpm * Double(to.speed.rate)
            tempoChange = a > 0 && b > 0 ? log2(b / a) : nil
            energyChange = Self.strength(to) - Self.strength(from)
            self.style = style
        }

        // Average two beats after the cue in the waveform envelope.
        // Sample a fixed number of points so long tracks cost no more.
        private static func strength(_ deck: Deck) -> Double {
            guard !deck.peaks.isEmpty, deck.duration > 0 else { return 0 }
            let start = deck.cue
            let span = min(deck.beat * 2, max(0, deck.duration - start))
            let count = deck.peaks.count
            var total = 0.0
            for i in 0..<96 {
                let pos = (start + span * Double(i) / 96) / deck.duration
                let sample = deck.peaks[min(count - 1, max(0, Int(Double(count) * pos)))]
                if sample.isFinite { total += min(1, abs(sample)) }
            }
            return total / 96
        }

        func similarity(to sample: Example) -> Double {
            let tempo: Double
            switch (tempoChange, sample.tempoChange) {
            case let (a?, b?): tempo = (a - b) / 0.12
            case (nil, nil): tempo = 0
            default: return 0
            }
            let energy = (energyChange - sample.energyChange) / 0.20
            return exp(-0.5 * (tempo * tempo + energy * energy))
        }

        var baseline: (style: Int, reason: String) {
            guard let change = tempoChange else { return (1, "Uncertain beat grid • echo out") }
            if abs(change)<0.075 {
                if energyChange < -0.08 {return (4,"Quieter entry • trade phrases")}
                return (3,"Close tempos • exchange bass")
            }
            if energyChange > 0.12 { return (6,"Stronger entry • tease the drop") }
            if change < -0.16 {return (7,"Slower entry • tape brake")}
            if change > 0.16 {return (5,"Faster entry • rising roll")}
            return (8,"Tempo change • reverse lift")
        }
    }

    private static let key = "mix.advisor.choices.v1"
    private let defaults: UserDefaults
    private var examples: [Example]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.data(forKey: Self.key)
        let decoded = saved.flatMap { try? JSONDecoder().decode([Example].self, from: $0) } ?? []
        examples = Array(decoded.filter { moveNames.indices.contains($0.style) }.suffix(64))
    }

    func suggest(_ from: Deck, _ to: Deck) -> (style: Int, reason: String) {
        let query = Example(from, to, style: 0)
        let baseline = query.baseline
        var votes = [Double](repeating:0,count:moveNames.count)
        // A weak rule prior keeps sparse or distant examples from dominating.
        votes[baseline.style] = 1.2
        var recency = 1.0
        for example in examples.reversed() {
            let weight = query.similarity(to: example)
            if weight >= 0.30 { votes[example.style] += weight * recency }
            recency *= 0.95
        }
        let winner = votes.indices.max { votes[$0] < votes[$1] } ?? baseline.style
        if winner == baseline.style { return baseline }
        let name = moveNames[winner]
        return (winner, "Your past mixes • " + name)
    }

    mutating func learn(_ from: Deck, _ to: Deck, style: Int) {
        guard moveNames.indices.contains(style) else { return }
        examples.append(Example(from, to, style: style))
        if examples.count > 64 { examples.removeFirst() }
        if let data = try? JSONEncoder().encode(examples) {
            defaults.set(data, forKey: Self.key)
        }
    }
}
