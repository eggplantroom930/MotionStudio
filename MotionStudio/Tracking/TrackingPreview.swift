import CoreGraphics
import CoreMedia

struct TrackingPreview {
    struct Frame {
        let region: CGRect?
        let translation: CGVector
        var outline: [CGPoint]? = nil
    }

    private struct Keyframe {
        let time: CGFloat
        let center: CGPoint
        let size: CGSize
        var approachSize: CGSize? = nil
        var velocity = CGVector.zero
        var measuredCenter: CGPoint { observedCenter ?? center }
        var observedCenter: CGPoint? = nil
        var outline: [CGPoint]? = nil
    }

    private static let smoothingRadius: CGFloat = 0.20
    private static let releaseDuration: CGFloat = 0.25

    private let startTime: CMTime
    private let keyframes: [Keyframe]
    private let lossTime: CGFloat?
    private let approachSpeed: ApproachSpeedCurve?

    var canBalanceApproach: Bool { approachSpeed != nil }

    // Build the motion curve once on the async executor, before playback.
    static func prepare(result: TrackingResult, geometry: VideoGeometry) async throws -> Self {
        let start = result.samples.first?.presentationTime.time ?? .zero
        var recorded: [Keyframe] = []
        var lossTime: CGFloat?
        for sample in result.samples {
            try Task.checkCancellation()
            let time = CGFloat(CMTimeSubtract(sample.presentationTime.time, start).seconds)
            guard time.isFinite, time >= 0, time > (recorded.last?.time ?? -.infinity) else {
                throw MediaError.invalidFrameTiming
            }
            guard let bounds = sample.bounds else {
                lossTime = time
                break
            }
            let region = geometry.displayRect(fromSourcePixels: bounds.rect)
            let approachSize = (sample.outline ?? sample.motion?.corners).flatMap(Self.polygonSize)
                .map { CGSize(width: $0, height: $0) }
                ?? CGSize(width: sqrt(bounds.width * bounds.height), height: sqrt(bounds.width * bounds.height))
            recorded.append(Keyframe(time: time, center: CGPoint(x: region.midX, y: region.midY),
                                     size: region.size, approachSize: approachSize,
                                     outline: sample.outline?.map(geometry.displayPoint(fromSourcePixels:))))
        }
        let keyframes = try smooth(recorded)
        let approachSpeed = ApproachSpeedCurve(samples: keyframes.map { ($0.time, $0.approachSize ?? $0.size) })
        return Self(startTime: start, keyframes: keyframes, lossTime: lossTime,
                    approachSpeed: approachSpeed)
    }

    private static func polygonSize(_ corners: [PixelPoint]) -> CGFloat? {
        guard corners.count >= 3 else { return nil }
        let area = zip(corners, corners.dropFirst() + corners.prefix(1)).reduce(0.0) { total, edge in
            total + edge.0.x * edge.1.y - edge.1.x * edge.0.y
        }
        return area != 0 && area.isFinite ? sqrt(abs(area) / 2) : nil
    }

    func playbackRate(at time: CMTime, strength: Double) -> Float {
        guard time.isNumeric, let approachSpeed else { return 1 }
        return approachSpeed.rate(at: CGFloat(CMTimeSubtract(time, startTime).seconds), strength: strength)
    }

    func frame(at time: CMTime, strength: Double, cropMargin: CGFloat = 0) -> Frame? {
        guard time.isNumeric else { return nil }
        let elapsed = CGFloat(CMTimeSubtract(time, startTime).seconds)
        guard elapsed.isFinite, elapsed >= 0, let anchor = keyframes.first?.center else { return nil }
        let amount = CGFloat(min(max(strength, 0), 1))

        if let lossTime, elapsed >= lossTime {
            let fraction = (elapsed - lossTime) / Self.releaseDuration
            guard fraction < 1, amount > 0, let last = keyframes.last else { return nil }
            let remaining = 1 - fraction * fraction * (3 - 2 * fraction)
            let end = correction(for: last, anchor: anchor, amount: amount, cropMargin: cropMargin)
            return Frame(region: nil, translation: CGVector(dx: end.dx * remaining, dy: end.dy * remaining))
        }

        let position = position(at: elapsed)
        let offset = correction(for: position, anchor: anchor, amount: amount, cropMargin: cropMargin)
        let region = CGRect(
            x: position.measuredCenter.x - position.size.width / 2,
            y: position.measuredCenter.y - position.size.height / 2,
            width: position.size.width,
            height: position.size.height
        )
        return Frame(region: region, translation: offset, outline: position.outline)
    }

    private func correction(for frame: Keyframe, anchor: CGPoint, amount: CGFloat, cropMargin: CGFloat) -> CGVector {
        let baseX = (anchor.x - frame.center.x) * amount
        let baseY = (anchor.y - frame.center.y) * amount
        // When zoom has left room in the needed direction, cancel the high-frequency residual too.
        func withinMargin(_ residual: CGFloat, base: CGFloat) -> CGFloat {
            guard cropMargin > 0 else { return 0 }
            let available = max(0, cropMargin - (residual < 0 ? -base : base))
            return min(available, abs(residual)) * (residual < 0 ? -1 : 1)
        }
        let residualX = (frame.center.x - frame.measuredCenter.x) * amount
        let residualY = (frame.center.y - frame.measuredCenter.y) * amount
        return CGVector(dx: baseX + withinMargin(residualX, base: baseX),
                        dy: baseY + withinMargin(residualY, base: baseY))
    }

    private func position(at time: CGFloat) -> Keyframe {
        var lower = 0
        var upper = keyframes.count - 1
        if time >= keyframes[upper].time { return keyframes[upper] }

        while lower + 1 < upper {
            let middle = lower + (upper - lower) / 2
            if keyframes[middle].time <= time { lower = middle } else { upper = middle }
        }

        let start = keyframes[lower]
        let end = keyframes[upper]
        let duration = end.time - start.time
        let fraction = (time - start.time) / duration
        let inverse = 1 - fraction
        let blend = fraction * fraction * (3 - 2 * fraction)
        let startSlope = fraction * inverse * inverse * duration
        let endSlope = -fraction * fraction * inverse * duration
        let center = CGPoint(
            x: start.center.x + (end.center.x - start.center.x) * blend
                + start.velocity.dx * startSlope + end.velocity.dx * endSlope,
            y: start.center.y + (end.center.y - start.center.y) * blend
                + start.velocity.dy * startSlope + end.velocity.dy * endSlope
        )
        let size = CGSize(
            width: start.size.width + (end.size.width - start.size.width) * fraction,
            height: start.size.height + (end.size.height - start.size.height) * fraction
        )
        let observed = CGPoint(x: start.measuredCenter.x + (end.measuredCenter.x - start.measuredCenter.x) * fraction,
                               y: start.measuredCenter.y + (end.measuredCenter.y - start.measuredCenter.y) * fraction)
        let outline: [CGPoint]?
        if let a = start.outline, let b = end.outline, a.count == b.count {
            outline = zip(a, b).map { first, last in
                CGPoint(x: first.x + (last.x - first.x) * fraction, y: first.y + (last.y - first.y) * fraction)
            }
        } else {
            outline = fraction < 0.5 ? start.outline : end.outline
        }
        return Keyframe(time: time, center: center, size: size, observedCenter: observed, outline: outline)
    }

    private static func smooth(_ input: [Keyframe]) throws -> [Keyframe] {
        guard input.count > 1 else { return input }
        var output: [Keyframe] = []
        output.reserveCapacity(input.count)
        var left = 0
        var right = 0

        for point in input {
            try Task.checkCancellation()
            while input[left].time < point.time - smoothingRadius { left += 1 }
            while right < input.count, input[right].time <= point.time + smoothingRadius { right += 1 }

            // Fit the local position against time so steady motion keeps its speed.
            var weight: CGFloat = 0
            var time: CGFloat = 0
            var timeSquared: CGFloat = 0
            var x: CGFloat = 0
            var y: CGFloat = 0
            var timeX: CGFloat = 0
            var timeY: CGFloat = 0
            var width: CGFloat = 0
            var height: CGFloat = 0
            var approachEdge: CGFloat = 0
            for neighbor in input[left..<right] {
                let delta = neighbor.time - point.time
                let falloff = 1 - abs(delta) / smoothingRadius
                let w = falloff * falloff
                weight += w
                time += w * delta
                timeSquared += w * delta * delta
                x += w * neighbor.center.x
                y += w * neighbor.center.y
                timeX += w * delta * neighbor.center.x
                timeY += w * delta * neighbor.center.y
                width += w * neighbor.size.width
                height += w * neighbor.size.height
                approachEdge += w * (neighbor.approachSize?.width ?? 0)
            }

            let determinant = weight * timeSquared - time * time
            let center = determinant > 0.000000000001
                ? CGPoint(x: (timeSquared * x - time * timeX) / determinant,
                          y: (timeSquared * y - time * timeY) / determinant)
                : CGPoint(x: x / weight, y: y / weight)
            let edge = approachEdge / weight
            output.append(Keyframe(time: point.time, center: center, size: CGSize(width: width / weight, height: height / weight),
                                   approachSize: CGSize(width: edge, height: edge), observedCenter: point.center,
                                   outline: point.outline))
        }

        for index in output.indices {
            // Limit tangents to the neighboring directions to avoid overshooting turns.
            let current = output[index]
            let before = index > 0 ? output[index - 1] : current
            let after = index + 1 < output.count ? output[index + 1] : current
            output[index].velocity = CGVector(
                dx: tangent(before.center.x, current.center.x, after.center.x, current.time - before.time, after.time - current.time),
                dy: tangent(before.center.y, current.center.y, after.center.y, current.time - before.time, after.time - current.time)
            )
        }
        return output
    }

    private static func tangent(_ before: CGFloat, _ current: CGFloat, _ after: CGFloat, _ left: CGFloat, _ right: CGFloat) -> CGFloat {
        if left == 0 { return (after - current) / right }
        if right == 0 { return (current - before) / left }
        let incoming = (current - before) / left
        let outgoing = (after - current) / right
        guard incoming * outgoing > 0 else { return 0 }
        return 2 * incoming * outgoing / (incoming + outgoing)
    }
}
