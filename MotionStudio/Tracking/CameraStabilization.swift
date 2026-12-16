import AVFoundation
#if canImport(OpenCVTrackingBridge)
import OpenCVTrackingBridge
#endif

struct CameraStabilization: Codable, Equatable {
    struct Sample: Codable, Equatable {
        let time: MediaTimestamp
        let segment: Int
        let position: CGPoint
        var measuredPosition: CGPoint?
    }

    let corrections: [Sample]

    func measuredDisplacement(from start: CMTime, to end: CMTime) -> CGVector? {
        guard let first = samplePosition(at: start), let last = samplePosition(at: end), first.segment == last.segment else { return nil }
        return CGVector(dx: last.position.x - first.position.x, dy: last.position.y - first.position.y)
    }

    private func samplePosition(at time: CMTime) -> (segment: Int, position: CGPoint)? {
        guard time.isNumeric, let first = corrections.first, let final = corrections.last,
              time >= first.time.time, time <= final.time.time else { return nil }
        var low = 0, high = corrections.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if corrections[middle].time.time <= time { low = middle } else { high = middle - 1 }
        }
        let a = corrections[low]
        let from = a.measuredPosition ?? a.position
        if time == a.time.time { return (a.segment, from) }
        guard low + 1 < corrections.count else { return nil }
        let b = corrections[low + 1]
        guard a.segment == b.segment else { return nil }
        let to = b.measuredPosition ?? b.position
        let fraction = CMTimeSubtract(time, a.time.time).seconds / CMTimeSubtract(b.time.time, a.time.time).seconds
        return (a.segment, CGPoint(x: from.x + (to.x - from.x) * fraction, y: from.y + (to.y - from.y) * fraction))
    }

    func translation(at time: CMTime, strength: Double, margin: CGFloat, framing: StabilizationFraming) -> CGVector {
        guard time.isNumeric, let first = corrections.first, let last = corrections.last,
              time >= first.time.time, time <= last.time.time else { return .zero }
        var low = 0
        var high = corrections.count - 1
        while low < high {
            let middle = low + (high - low + 1) / 2
            if corrections[middle].time.time <= time { low = middle }
            else { high = middle - 1 }
        }
        let a = corrections[low]
        var value = a.position
        if low + 1 < corrections.count {
            let b = corrections[low + 1]
            if a.segment == b.segment {
                let fraction = CMTimeSubtract(time, a.time.time).seconds / CMTimeSubtract(b.time.time, a.time.time).seconds
                value.x += (b.position.x - a.position.x) * fraction
                value.y += (b.position.y - a.position.y) * fraction
            }
        }
        let amount = min(1, max(0, strength))
        return CGVector(dx: framing.reframe(value.x * amount, margin: margin),
                        dy: framing.reframe(value.y * amount, margin: margin))
    }

    static func fit(_ path: [Sample]) throws -> Self {
        let radius = 0.60
        let times = path.map { $0.time.time.seconds }
        var left = 0, right = 0
        var smoothed: [Sample] = []
        smoothed.reserveCapacity(path.count)
        for (index, point) in path.enumerated() {
            try Task.checkCancellation()
            let time = times[index]
            while path[left].segment != point.segment || times[left] < time - radius { left += 1 }
            right = max(right, index)
            while right + 1 < path.count, path[right + 1].segment == point.segment, times[right + 1] <= time + radius { right += 1 }
            var w = 0.0, dt = 0.0, dt2 = 0.0
            var x = 0.0, y = 0.0, xt = 0.0, yt = 0.0
            for neighbor in left...right {
                let delta = times[neighbor] - time
                let edge = 1 - abs(delta) / radius
                let weight = edge * edge
                let value = path[neighbor].position
                w += weight
                dt += weight * delta
                dt2 += weight * delta * delta
                x += weight * value.x
                y += weight * value.y
                xt += weight * delta * value.x
                yt += weight * delta * value.y
            }
            let det = w * dt2 - dt * dt
            let trend = det > 0.000000001 ? CGPoint(x: (dt2 * x - dt * xt) / det, y: (dt2 * y - dt * yt) / det)
                : CGPoint(x: x / w, y: y / w)
            // Ease the correction near segment boundaries instead of carrying shake across a cut.
            let distance = min(time - times[left], times[right] - time)
            let t = min(1, max(0, distance / 0.16))
            let fade = t * t * (3 - 2 * t)
            let correction = CGPoint(x: (trend.x - point.position.x) * fade, y: (trend.y - point.position.y) * fade)
            smoothed.append(Sample(time: point.time, segment: point.segment, position: correction, measuredPosition: point.position))
        }
        return Self(corrections: smoothed)
    }

    static func analyze(clip: VideoClip, useBackgroundFeatures: Bool = false, excluding subject: TrackingResult? = nil,
                        frames frameRange: ClosedRange<Int>? = nil,
                        progress: @MainActor (TrackingProgress) -> Void) async throws -> Self {
        #if MOTIONSTUDIO_OPENCV
        guard let observer = ms_cv_camera_create() else { throw TrackingBackendError.processingFailed }
        defer { ms_cv_camera_destroy(observer) }
        let timestamps = clip.frames.timestamps
        let frames = frameRange ?? 0...(timestamps.count - 1)
        guard timestamps.indices.contains(frames.lowerBound), timestamps.indices.contains(frames.upperBound) else {
            throw MediaError.frameUnavailable
        }
        let decoder = try VideoDecoder(asset: clip.asset, track: clip.track, start: timestamps[frames.lowerBound])
        let proxy = try AnalysisProxy(sourceSize: clip.geometry.encodedSize, longestEdge: useBackgroundFeatures ? 768 : 512)
        let raster = clip.geometry.encodedSize
        let origin = clip.geometry.displayPoint(fromSourcePixels: PixelPoint(x: 0, y: 0))
        var path: [Sample] = []
        path.reserveCapacity(frames.count)
        var position = CGPoint.zero
        var segment = 0
        for index in frames {
            try Task.checkCancellation()
            let time = timestamps[index]
            let step: CGPoint? = try autoreleasepool {
                var current = try decoder.next()
                while index == frames.lowerBound, let frame = current, frame.pts < time { current = try decoder.next() }
                guard let current, current.pts == time else { throw MediaError.frameUnavailable }
                let pixels = try proxy.makeFrame(from: current.pixels)
                var measured = MSOpenCVPoint()
                let status: Int32
                if useBackgroundFeatures {
                    let box = subject?.sample(at: index)?.bounds?.rect ?? .zero
                    let excluded = MSOpenCVRect(x: box.minX / raster.width, y: box.minY / raster.height,
                                                width: box.width / raster.width, height: box.height / raster.height)
                    status = ms_cv_camera_step_background_pixel_buffer(observer, pixels, excluded, &measured)
                } else {
                    status = ms_cv_camera_step_pixel_buffer(observer, pixels, &measured)
                }
                guard status >= 0 else { throw TrackingBackendError.processingFailed }
                guard status == 1 else { return nil }
                let point = clip.geometry.displayPoint(fromSourcePixels: PixelPoint(x: measured.x * raster.width, y: measured.y * raster.height))
                return CGPoint(x: point.x - origin.x, y: point.y - origin.y)
            }
            if let step {
                position.x += step.x
                position.y += step.y
            } else {
                position = .zero
                segment += 1
            }
            path.append(Sample(time: MediaTimestamp(time), segment: segment, position: position))
            let processed = index - frames.lowerBound + 1
            if processed == 1 || processed.isMultiple(of: 8) || processed == frames.count {
                await progress(TrackingProgress(processed: processed, total: frames.count))
            }
        }
        return try fit(path)
        #else
        throw TrackingBackendError.unavailable
        #endif
    }
}
