import CoreMedia

/// Inclusive frame indices in the original clip, independent of preview and export speeds.
struct ClipTrim: Codable, Equatable {
    enum Boundary: String, CaseIterable, Identifiable {
        case start, end
        var id: Self { self }
    }

    let first: Int
    let last: Int

    static func entire(_ frames: FrameIndex) -> ClipTrim {
        ClipTrim(first: 0, last: frames.timestamps.count - 1)
    }

    func indices(in frameIndex: FrameIndex) -> ClosedRange<Int> {
        let limit = frameIndex.timestamps.count - 1
        let start = min(limit, max(0, first))
        return start...min(limit, max(start, last))
    }

    func allowedFrames(for boundary: Boundary, in frames: FrameIndex) -> ClosedRange<Int> {
        let range = indices(in: frames)
        switch boundary {
        case .start: return 0...range.upperBound
        case .end: return range.lowerBound...(frames.timestamps.count - 1)
        }
    }

    func setting(_ boundary: Boundary, to index: Int, in frames: FrameIndex) -> ClipTrim {
        let range = indices(in: frames)
        let allowed = allowedFrames(for: boundary, in: frames)
        let bounded = min(allowed.upperBound, max(allowed.lowerBound, index))
        switch boundary {
        case .start: return ClipTrim(first: bounded, last: range.upperBound)
        case .end: return ClipTrim(first: range.lowerBound, last: bounded)
        }
    }

    func timeRange(in clip: VideoClip) -> CMTimeRange {
        let range = indices(in: clip.frames)
        let frames = clip.frames.timestamps
        let end = frames.indices.contains(range.upperBound + 1) ? frames[range.upperBound + 1] : clip.videoRange.end
        return CMTimeRange(start: frames[range.lowerBound], end: end)
    }
}
