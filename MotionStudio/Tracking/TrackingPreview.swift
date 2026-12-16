import CoreGraphics
import CoreMedia

struct TrackingPreview {
    struct Frame {
        let region: CGRect?
        let translation: CGVector
        var outline: [CGPoint]? = nil
        var subjectPoint: CGPoint? = nil
        var destination: CGPoint? = nil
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
        var corners: [CGPoint]? = nil

        var measuredBounds: CGRect {
            CGRect(x: measuredCenter.x - size.width / 2, y: measuredCenter.y - size.height / 2,
                   width: size.width, height: size.height)
        }

        var subjectCoordinates: SubjectCoordinates? { corners.flatMap { SubjectCoordinates(corners: $0) } }

        func measuredPoint(_ local: CGPoint) -> CGPoint {
            if let point = subjectCoordinates?.project(local), point.x.isFinite, point.y.isFinite { return point }
            let region = measuredBounds
            return CGPoint(x: region.minX + local.x * region.width, y: region.minY + local.y * region.height)
        }
    }

    private static let smoothingRadius: CGFloat = 0.20
    private static let releaseDuration: CGFloat = 0.25

    private let startTime: CMTime
    let lastTime: CMTime
    var firstTime: CMTime { startTime }
    private let keyframes: [Keyframe]
    private struct Loss {
        let time: CGFloat
        let before: Int
        let after: Int?
    }

    private struct SpeedSection {
        let start: CGFloat
        let end: CGFloat
        let curves: [SpeedAnalysisMode: ApproachSpeedCurve]
    }

    private let losses: [Loss]
    private let speedSections: [SpeedSection]

    var canBalanceApproach: Bool { !speedSections.isEmpty }
    func canBalanceApproach(in mode: SpeedAnalysisMode) -> Bool {
        speedSections.contains { $0.curves[mode] != nil }
    }

    // Build the motion curve once on the async executor, before playback.
    static func prepare(result: TrackingResult, geometry: VideoGeometry) async throws -> Self {
        let start = result.samples.first?.presentationTime.time ?? .zero
        var recorded: [Keyframe] = []
        var last = start
        var losses: [Loss] = []
        var speedSections: [SpeedSection] = []
        var pendingLoss: CGFloat?
        var runStart = 0
        var previousTime = -CGFloat.infinity
        let order = geometry.displayCornerOrder()
        for sample in result.samples {
            try Task.checkCancellation()
            let time = CGFloat(CMTimeSubtract(sample.presentationTime.time, start).seconds)
            guard time.isFinite, time >= 0, time > previousTime else { throw MediaError.invalidFrameTiming }
            previousTime = time
            guard let bounds = sample.bounds else {
                if pendingLoss == nil, !recorded.isEmpty { pendingLoss = time }
                continue
            }
            if let pendingLoss {
                losses.append(Loss(time: pendingLoss, before: recorded.count - 1, after: recorded.count))
                try smoothRun(from: runStart, in: &recorded, speeds: &speedSections)
                runStart = recorded.count
            }
            pendingLoss = nil
            let region = geometry.displayRect(fromSourcePixels: bounds.rect)
            let approachSize = (sample.outline ?? sample.motion?.corners).flatMap(Self.polygonSize)
                .map { CGSize(width: $0, height: $0) }
                ?? CGSize(width: sqrt(bounds.width * bounds.height), height: sqrt(bounds.width * bounds.height))
            let encoded = bounds.rect
            let corners = sample.motion?.corners ?? [
                PixelPoint(x: encoded.minX, y: encoded.minY), PixelPoint(x: encoded.maxX, y: encoded.minY),
                PixelPoint(x: encoded.maxX, y: encoded.maxY), PixelPoint(x: encoded.minX, y: encoded.maxY)
            ]
            let projected = order.count == 4 && corners.count == 4
                ? order.map { geometry.displayPoint(fromSourcePixels: corners[$0]) } : nil
            recorded.append(Keyframe(time: time, center: CGPoint(x: region.midX, y: region.midY),
                                     size: region.size, approachSize: approachSize,
                                     outline: sample.outline?.map(geometry.displayPoint(fromSourcePixels:)), corners: projected))
            last = sample.presentationTime.time
        }
        if let pendingLoss { losses.append(Loss(time: pendingLoss, before: recorded.count - 1, after: nil)) }
        try smoothRun(from: runStart, in: &recorded, speeds: &speedSections)
        return Self(startTime: start, lastTime: last, keyframes: recorded, losses: losses, speedSections: speedSections)
    }

    private static func smoothRun(from start: Int, in frames: inout [Keyframe], speeds: inout [SpeedSection]) throws {
        guard frames.indices.contains(start) else { return }
        let run = try smooth(Array(frames[start...]))
        frames.replaceSubrange(start..., with: run)
        guard let first = run.first, let last = run.last, last.time - first.time >= 0.5 else { return }
        // Keep the speed signal independent of frame rate and the heavier motion/outline processing.
        var scaleSamples = [(first.time, first.approachSize ?? first.size)]
        for point in run.dropFirst().dropLast() where point.time >= scaleSamples.last!.0 + 0.089 {
            scaleSamples.append((point.time, point.approachSize ?? point.size))
        }
        scaleSamples.append((last.time, last.approachSize ?? last.size))
        var curves: [SpeedAnalysisMode: ApproachSpeedCurve] = [:]
        for mode in SpeedAnalysisMode.available {
            try Task.checkCancellation()
            curves[mode] = ApproachSpeedCurve(samples: scaleSamples, mode: mode)
        }
        if !curves.isEmpty { speeds.append(SpeedSection(start: first.time, end: last.time, curves: curves)) }
    }

    private static func polygonSize(_ corners: [PixelPoint]) -> CGFloat? {
        guard corners.count >= 3 else { return nil }
        let area = zip(corners, corners.dropFirst() + corners.prefix(1)).reduce(0.0) { total, edge in
            total + edge.0.x * edge.1.y - edge.1.x * edge.0.y
        }
        return area != 0 && area.isFinite ? sqrt(abs(area) / 2) : nil
    }

    func playbackRate(at time: CMTime, strength: Double, mode: SpeedAnalysisMode = .light) -> Float {
        guard time.isNumeric else { return 1 }
        let elapsed = CGFloat(CMTimeSubtract(time, startTime).seconds)
        guard let section = speedSections.first(where: { $0.start <= elapsed && elapsed <= $0.end }) else { return 1 }
        return section.curves[mode]?.rate(at: elapsed, strength: strength) ?? 1
    }

    func measuredDisplacement(from start: CMTime, to end: CMTime) -> CGVector? {
        guard start.isNumeric, end.isNumeric, start >= startTime, end <= lastTime, !keyframes.isEmpty else { return nil }
        let a = CGFloat(CMTimeSubtract(start, startTime).seconds)
        let b = CGFloat(CMTimeSubtract(end, startTime).seconds)
        guard loss(at: a) == nil, loss(at: b) == nil else { return nil }
        let first = position(at: a).measuredCenter, last = position(at: b).measuredCenter
        return CGVector(dx: last.x - first.x, dy: last.y - first.y)
    }

    func subjectAnchor(at time: CMTime, sourcePoint: CGPoint) -> CGPoint? {
        guard time.isNumeric, !keyframes.isEmpty else { return nil }
        let elapsed = CGFloat(CMTimeSubtract(time, startTime).seconds)
        guard elapsed >= 0, loss(at: elapsed) == nil else { return nil }
        let sample = position(at: elapsed)
        if let local = sample.subjectCoordinates?.unproject(sourcePoint), local.x.isFinite, local.y.isFinite {
            return StabilizationFraming.unitPoint(local)
        }
        let bounds = sample.measuredBounds
        guard !bounds.isEmpty else { return nil }
        return StabilizationFraming.unitPoint(CGPoint(x: (sourcePoint.x - bounds.minX) / bounds.width,
                                                      y: (sourcePoint.y - bounds.minY) / bounds.height))
    }

    func frame(at time: CMTime, strength: Double, cropMargin: CGFloat = 0,
               framing: StabilizationFraming = .init(), zoom: CGFloat = 1) -> Frame? {
        guard time.isNumeric else { return nil }
        let elapsed = CGFloat(CMTimeSubtract(time, startTime).seconds)
        guard elapsed.isFinite, elapsed >= 0, let first = keyframes.first else { return nil }
        let amount = CGFloat(min(max(strength, 0), 1))
        let seed = first.measuredPoint(framing.subject)
        let original = CGPoint(x: seed.x + first.center.x - first.measuredCenter.x,
                               y: seed.y + first.center.y - first.measuredCenter.y)
        let destination = framing.destination(at: time, first: startTime, last: lastTime, original: original, zoom: zoom)
        let anchor = CGPoint(x: 0.5 + (destination.x - 0.5) / zoom, y: 0.5 + (destination.y - 0.5) / zoom)

        if let gap = loss(at: elapsed) {
            guard amount > 0 else { return nil }
            let before = keyframes[gap.before]
            let from = correction(for: before, anchor: anchor, amount: amount, cropMargin: cropMargin, framing: framing)
            if let after = gap.after {
                let next = keyframes[after]
                let fraction = (elapsed - before.time) / (next.time - before.time)
                let weight = fraction * fraction * (3 - 2 * fraction)
                let to = correction(for: next, anchor: anchor, amount: amount, cropMargin: cropMargin, framing: framing)
                return Frame(region: nil, translation: CGVector(dx: from.dx + (to.dx - from.dx) * weight,
                                                                 dy: from.dy + (to.dy - from.dy) * weight))
            }
            let fraction = (elapsed - gap.time) / Self.releaseDuration
            guard fraction < 1 else { return nil }
            let remaining = 1 - fraction * fraction * (3 - 2 * fraction)
            return Frame(region: nil, translation: CGVector(dx: from.dx * remaining, dy: from.dy * remaining))
        }

        let position = position(at: elapsed)
        let offset = correction(for: position, anchor: anchor, amount: amount, cropMargin: cropMargin, framing: framing)
        return Frame(region: position.measuredBounds, translation: offset, outline: position.outline,
                     subjectPoint: position.measuredPoint(framing.subject), destination: destination)
    }

    private func loss(at elapsed: CGFloat) -> Loss? {
        losses.first { gap in
            guard gap.time <= elapsed else { return false }
            return gap.after.map { elapsed < keyframes[$0].time } ?? true
        }
    }

    private func correction(for frame: Keyframe, anchor: CGPoint, amount: CGFloat, cropMargin: CGFloat,
                            framing: StabilizationFraming) -> CGVector {
        let measured = frame.measuredPoint(framing.subject)
        let smooth = CGPoint(x: measured.x + frame.center.x - frame.measuredCenter.x,
                             y: measured.y + frame.center.y - frame.measuredCenter.y)
        let baseX = framing.reframe((anchor.x - smooth.x) * amount, margin: cropMargin)
        let baseY = framing.reframe((anchor.y - smooth.y) * amount, margin: cropMargin)
        // When zoom has left room in the needed direction, cancel the high-frequency residual too.
        func withinMargin(_ residual: CGFloat, base: CGFloat) -> CGFloat {
            guard cropMargin > 0 else { return 0 }
            let available = max(0, cropMargin - (residual < 0 ? -base : base))
            return min(available, abs(residual)) * (residual < 0 ? -1 : 1)
        }
        let residualX = (smooth.x - measured.x) * amount
        let residualY = (smooth.y - measured.y) * amount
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
        func interpolate(_ a: [CGPoint]?, _ b: [CGPoint]?) -> [CGPoint]? {
            guard let a, let b, a.count == b.count else { return fraction < 0.5 ? a : b }
            return zip(a, b).map { first, last in
                CGPoint(x: first.x + (last.x - first.x) * fraction, y: first.y + (last.y - first.y) * fraction)
            }
        }
        return Keyframe(time: time, center: center, size: size, observedCenter: observed,
                        outline: interpolate(start.outline, end.outline), corners: interpolate(start.corners, end.corners))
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
                                   outline: point.outline, corners: point.corners))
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
