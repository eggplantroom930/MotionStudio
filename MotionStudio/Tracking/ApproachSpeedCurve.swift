import CoreGraphics
import Foundation
#if canImport(OpenCVTrackingBridge)
import OpenCVTrackingBridge
#endif

enum SpeedAnalysisMode: String, CaseIterable, Codable, Identifiable {
    case light, kalman, robust
    var id: Self { self }

    var title: String {
        switch self {
        case .light: "1 · 가벼움 · 크기 기울기"
        case .kalman: "2 · 균형 · OpenCV Kalman"
        case .robust: "3 · 고정밀 · OpenCV Huber"
        }
    }

    static var available: [Self] {
        #if MOTIONSTUDIO_OPENCV
        allCases
        #else
        [.light]
        #endif
    }
}

/// Playback rates derived from growth of the tracked target's apparent size.
struct ApproachSpeedCurve {
    private let times: [CGFloat]
    private let rates: [CGFloat]

    init?(samples: [(time: CGFloat, size: CGSize)], mode: SpeedAnalysisMode = .light) {
        guard samples.count >= 4, let first = samples.first, let last = samples.last else { return nil }
        let duration = last.time - first.time
        guard duration >= 0.5 else { return nil }

        guard samples.allSatisfy({ $0.size.width > 0 && $0.size.height > 0 }) else { return nil }
        let sizes = samples.map { log(sqrt($0.size.width * $0.size.height)) }
        let growth = sizes[sizes.count - 1] - sizes[0]
        let direction: CGFloat = growth < 0 ? -1 : 1
        let derivatives = Self.estimates(times: samples.map { Double($0.time) }, values: sizes.map(Double.init), mode: mode)
        let increasing = derivatives?.filter { $0 > 0.035 }.sorted() ?? []
        let decreasing = derivatives?.filter { $0 < -0.035 }.map { -$0 }.sorted() ?? []
        let mixed = min(increasing.count, decreasing.count) >= max(3, samples.count / 8)
        let sizeSpread: CGFloat
        if mixed {
            let values = sizes.sorted()
            let margin = values.count / 10
            sizeSpread = values[values.count - 1 - margin] - values[margin]
        } else { sizeSpread = abs(growth) }
        guard sizeSpread >= log(1.08) else { return nil }

        let averageSpeed = max(0.035, abs(growth) / duration)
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
            let derivative = derivatives?[index] ?? Double((sizes[right] - sizes[left]) / span)
            let local: CGFloat = mixed ? abs(CGFloat(derivative)) : CGFloat(derivative) * direction
            let group = derivative < 0 ? decreasing : increasing
            let reference = mixed && !group.isEmpty ? CGFloat(group[group.count / 2]) : averageSpeed
            let limitedSpeed = max(local, reference / 1.6)
            let directionWeight = mixed ? min(1, local / 0.065) : min(1, max(0, 1 + local / (reference * 0.25)))
            let rate = min(1.6, max(0.6, reference / limitedSpeed))
            let edge = min(1, (sample.time - first.time) / 0.25, (last.time - sample.time) / 0.25)
            let fade = edge * edge * (3 - 2 * edge)
            rates.append(1 + (rate - 1) * fade * directionWeight)
        }
        self.times = samples.map(\.time)
        self.rates = rates
    }

    private static func estimates(times: [Double], values: [Double], mode: SpeedAnalysisMode) -> [Double]? {
        #if MOTIONSTUDIO_OPENCV
        guard mode != .light else { return nil }
        var output = Array(repeating: 0.0, count: times.count)
        guard ms_cv_speed_derivatives(times, values, times.count, mode == .kalman ? 1 : 2, &output) == 1,
              output.allSatisfy(\.isFinite) else { return nil }
        return output
        #else
        return nil
        #endif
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
