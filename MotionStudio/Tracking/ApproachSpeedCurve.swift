import CoreGraphics
import Foundation

/// Playback rates derived from growth of the tracked target's apparent size.
struct ApproachSpeedCurve {
    private let times: [CGFloat]
    private let rates: [CGFloat]

    init?(samples: [(time: CGFloat, size: CGSize)]) {
        guard samples.count >= 4, let first = samples.first, let last = samples.last else { return nil }
        let duration = last.time - first.time
        guard duration >= 0.5 else { return nil }

        guard samples.allSatisfy({ $0.size.width > 0 && $0.size.height > 0 }) else { return nil }
        let sizes = samples.map { log(sqrt($0.size.width * $0.size.height)) }
        let growth = sizes[sizes.count - 1] - sizes[0]
        guard growth >= log(1.08) else { return nil }

        let averageSpeed = growth / duration
        let window: CGFloat = 0.46
        var left = 0
        var right = 1
        var rates: [CGFloat] = []
        rates.reserveCapacity(samples.count)

        for (index, sample) in samples.enumerated() {
            while left < index, samples[left + 1].time <= sample.time - window { left += 1 }
            right = max(right, index)
            while right + 1 < samples.count, samples[right].time < sample.time + window { right += 1 }

            let span = samples[right].time - samples[left].time
            let localSpeed = (sizes[right] - sizes[left]) / span
            let limitedSpeed = max(localSpeed, averageSpeed / 1.6)
            // Fade away approaching correction as the target starts receding.
            let directionWeight = min(1, max(0, 1 + localSpeed / (averageSpeed * 0.25)))
            let rate = min(1.6, max(0.6, averageSpeed / limitedSpeed))
            let edge = min(1, (sample.time - first.time) / 0.25, (last.time - sample.time) / 0.25)
            let fade = edge * edge * (3 - 2 * edge)
            rates.append(1 + (rate - 1) * fade * directionWeight)
        }
        self.times = samples.map(\.time)
        self.rates = rates
    }

    func rate(at time: CGFloat, strength: Double) -> Float {
        guard time.isFinite, time > times[0], time < times[times.count - 1] else { return 1 }
        var lower = 0
        var upper = times.count - 1
        while lower + 1 < upper {
            let middle = lower + (upper - lower) / 2
            if times[middle] <= time { lower = middle } else { upper = middle }
        }

        let fraction = (time - times[lower]) / (times[upper] - times[lower])
        let rate = rates[lower] + (rates[upper] - rates[lower]) * fraction
        return Float(1 + (rate - 1) * CGFloat(min(1, max(0, strength))))
    }
}
