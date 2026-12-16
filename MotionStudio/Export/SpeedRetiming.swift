import AVFoundation

/// Maps source timestamps onto the same piecewise speeds used for edited exports.
struct SpeedRetiming {
    private struct Segment {
        let source: CMTimeRange
        let target: CMTimeRange
    }

    private static let timescale: CMTimeScale = 60_000
    private let segments: [Segment]

    static func make(clip: VideoClip, appearance: VideoPhotoExport.Appearance) async throws -> SpeedRetiming? {
        guard appearance.speedStrength > 0, let preview = appearance.speedTracking ?? appearance.tracking,
              preview.canBalanceApproach(in: appearance.speedMode) else { return nil }
        let duration = try await clip.asset.load(.duration)
        return SpeedRetiming(frames: clip.frames.timestamps, duration: duration) {
            preview.playbackRate(at: $0, strength: appearance.speedStrength, mode: appearance.speedMode)
        }
    }

    init?(frames: [CMTime], duration: CMTime, rate: (CMTime) -> Float) {
        guard duration.isNumeric, duration > .zero else { return nil }
        var bounds: [CMTime] = [.zero]
        var previous = CMTime.zero
        for time in frames where time < duration && CMTimeSubtract(time, previous).seconds >= 0.32 {
            bounds.append(time)
            previous = time
        }
        if bounds.count > 1, CMTimeSubtract(duration, previous).seconds < 0.12 { bounds.removeLast() }
        bounds.append(duration)

        var targetStart = CMTime.zero
        var segments: [Segment] = []
        var changesSpeed = false
        for (start, end) in zip(bounds, bounds.dropFirst()) {
            let source = CMTimeRange(start: start, end: end)
            let midpoint = CMTimeAdd(start, CMTimeMultiplyByRatio(source.duration, multiplier: 1, divisor: 2))
            let sampled = rate(midpoint)
            let speed = abs(sampled - 1) >= 0.015 ? sampled : 1
            let duration = speed == 1 ? source.duration : CMTime(
                seconds: source.duration.seconds / Double(speed), preferredTimescale: Self.timescale
            )
            changesSpeed = changesSpeed || speed != 1
            let target = CMTimeRange(start: targetStart, duration: duration)
            segments.append(Segment(source: source, target: target))
            targetStart = target.end
        }
        guard changesSpeed else { return nil }
        self.segments = segments
    }

    func sourceTime(at target: CMTime) -> CMTime { map(target, from: \.target, to: \.source) }
    func targetTime(at source: CMTime) -> CMTime { map(source, from: \.source, to: \.target) }

    private func map(_ time: CMTime, from: KeyPath<Segment, CMTimeRange>, to: KeyPath<Segment, CMTimeRange>) -> CMTime {
        guard time.isNumeric, time > .zero, let last = segments.last else { return time }
        if time >= last[keyPath: from].end {
            return CMTimeAdd(last[keyPath: to].end, CMTimeSubtract(time, last[keyPath: from].end))
        }
        var lower = 0
        var upper = segments.count - 1
        while lower < upper {
            let middle = (lower + upper) / 2
            if segments[middle][keyPath: from].end <= time { lower = middle + 1 } else { upper = middle }
        }
        let segment = segments[lower]
        return CMTimeMapTimeFromRangeToRange(time, fromRange: segment[keyPath: from], toRange: segment[keyPath: to])
    }

    func composition(for clip: VideoClip) async throws -> (asset: AVMutableComposition, trackID: CMPersistentTrackID) {
        let asset = AVMutableComposition()
        guard let video = asset.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw VideoPhotoExport.ExportError.unsupported
        }
        let (range, transform) = try await clip.track.load(.timeRange, .preferredTransform)
        try video.insertTimeRange(range, of: clip.track, at: range.start)
        video.preferredTransform = transform

        for source in try await clip.asset.loadTracks(withMediaType: .audio) {
            let range = try await source.load(.timeRange)
            guard let audio = asset.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw VideoPhotoExport.ExportError.unsupported
            }
            try audio.insertTimeRange(range, of: source, at: range.start)
        }
        for segment in segments.reversed() where segment.source.duration != segment.target.duration {
            try Task.checkCancellation()
            asset.scaleTimeRange(segment.source, toDuration: segment.target.duration)
        }
        return (asset, video.trackID)
    }

    func matches(actual: CMTime, expected: CMTime, outputTimescale: CMTimeScale) -> Bool {
        // Retimed samples are quantized to the composition and the output media clocks.
        let tolerance = 1 / Double(max(1, outputTimescale)) + 1 / Double(Self.timescale)
        return abs(CMTimeSubtract(actual, expected).seconds) <= tolerance
    }
}
