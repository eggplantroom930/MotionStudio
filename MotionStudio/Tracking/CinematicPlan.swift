import CoreGraphics
import CoreMedia

/// An adaptive crop for a translation-only viewport. Its envelope is sampled on original frame PTS.
struct CinematicPlan: Codable, Equatable {
    static let zoomLimits = 1.0...1.45
    static let defaultLimit = 1.20

    struct Keyframe: Codable, Equatable {
        let time: MediaTimestamp
        let translation: CGPoint
        var envelope: CGFloat = 0
    }

    let keyframes: [Keyframe]
    let guardMargin: CGFloat

    private init(keyframes: [Keyframe], guardMargin: CGFloat) {
        self.keyframes = keyframes
        self.guardMargin = guardMargin
    }

    func subset(from start: CMTime, through end: CMTime) -> Self {
        Self(keyframes: keyframes.filter { $0.time.time >= start && $0.time.time <= end }, guardMargin: guardMargin)
    }

    init(requests: [Keyframe], displaySize: CGSize) throws {
        self.guardMargin = 1 / max(1, min(displaySize.width, displaySize.height))
        let times = requests.map { $0.time.time.seconds }
        var frames = requests.map { frame in
            let required = max(abs(frame.translation.x), abs(frame.translation.y))
            return Keyframe(time: frame.time, translation: frame.translation, envelope: required)
        }
        // Lead into a large correction and release the crop more slowly afterward.
        // Shifts beyond the largest allowed crop still affect their own frame, but
        // must not hold neighbouring frames at maximum zoom for longer.
        let cropLimit = (1 - 1 / Self.zoomLimits.upperBound) / 2
        var previous: CGFloat = 0
        for index in frames.indices {
            if index.isMultiple(of: 128) { try Task.checkCancellation() }
            let elapsed = index == 0 ? 0 : times[index] - times[index - 1]
            frames[index].envelope = max(frames[index].envelope, previous - elapsed * 0.105)
            previous = min(cropLimit, frames[index].envelope)
        }
        var next: CGFloat = 0
        for index in frames.indices.reversed() {
            let elapsed = index + 1 == times.count ? 0 : times[index + 1] - times[index]
            frames[index].envelope = max(frames[index].envelope, next - elapsed * 0.17)
            next = min(cropLimit, frames[index].envelope)
        }
        keyframes = frames
    }

    static func make(clip: VideoClip, tracking: TrackingPreview?, camera: CameraStabilization,
                     framing: StabilizationFraming) throws -> CinematicPlan {
        let times = camera.corrections.map { $0.time.time }
        var motion: [CGPoint] = []
        var subjectResidual: [CGPoint] = []
        motion.reserveCapacity(times.count)
        subjectResidual.reserveCapacity(times.count)
        for (index, time) in times.enumerated() {
            if index.isMultiple(of: 128) { try Task.checkCancellation() }
            let cameraShift = camera.corrections[index].position
            motion.append(cameraShift)
            if let lock = tracking?.frame(at: time, strength: 1, framing: framing) {
                subjectResidual.append(CGPoint(x: lock.translation.dx - cameraShift.x, y: lock.translation.dy - cameraShift.y))
            } else {
                subjectResidual.append(.zero)
            }
        }
        let segments = camera.corrections.map(\.segment)
        let seconds = times.map(\.seconds)
        let radius = 0.42
        var first = 0
        var last = 0
        var requests: [Keyframe] = []
        requests.reserveCapacity(times.count)
        for index in times.indices {
            if index.isMultiple(of: 128) { try Task.checkCancellation() }
            let now = seconds[index]
            let segment = segments[index]
            while segments[first] != segment || seconds[first] < now - radius { first += 1 }
            last = max(index, last)
            while last + 1 < times.count, segments[last + 1] == segment, seconds[last + 1] <= now + radius { last += 1 }
            var weight = 0.0
            var center = CGPoint.zero
            for neighbor in first...last {
                let distance = 1 - abs(seconds[neighbor] - now) / radius
                let influence = distance * distance
                weight += influence
                center.x += subjectResidual[neighbor].x * influence
                center.y += subjectResidual[neighbor].y * influence
            }
            let correction = CGPoint(x: motion[index].x + center.x / weight, y: motion[index].y + center.y / weight)
            requests.append(Keyframe(time: MediaTimestamp(times[index]), translation: correction))
        }
        return try CinematicPlan(requests: requests, displaySize: clip.geometry.displaySize)
    }

    func transform(at time: CMTime, zoomLimit: CGFloat) -> ViewportTransform {
        let identity = ViewportTransform(translation: .zero, zoom: 1)
        guard time.isNumeric, let first = keyframes.first, time >= first.time.time, let final = keyframes.last else { return identity }
        let maximum = min(Self.zoomLimits.upperBound, max(Self.zoomLimits.lowerBound, zoomLimit))
        let room = (1 - 1 / maximum) / 2 - guardMargin
        guard room > 0 else { return identity }

        var low = 0
        var high = keyframes.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if keyframes[middle].time.time <= time { low = middle }
            else { high = middle - 1 }
        }
        let start = keyframes[low]
        let end = low + 1 < keyframes.count ? keyframes[low + 1] : final
        let duration = CMTimeSubtract(end.time.time, start.time.time).seconds
        let fraction = duration > 0 ? CMTimeSubtract(time, start.time.time).seconds / duration : 0
        let envelope = start.envelope + (end.envelope - start.envelope) * fraction
        if envelope < guardMargin * 0.12 { return identity }
        let x = start.translation.x + (end.translation.x - start.translation.x) * fraction
        let y = start.translation.y + (end.translation.y - start.translation.y) * fraction

        // The envelope bounds each axis. Applying the same monotone limit to it and to
        // the translation keeps the viewport inside source pixels between samples as well.
        func withinRoom(_ value: CGFloat) -> CGFloat {
            let magnitude = abs(value)
            let knee = room * 0.86
            guard magnitude > knee else { return value }
            let width = room - knee
            let softened = room - width * exp(-(magnitude - knee) / width)
            return value < 0 ? -softened : softened
        }
        let margin = withinRoom(envelope) + guardMargin
        return ViewportTransform(translation: CGVector(dx: withinRoom(x), dy: withinRoom(y)), zoom: 1 / (1 - 2 * margin))
    }
}
