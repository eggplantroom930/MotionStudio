import CoreMedia

/// Inclusive frame indices in the original clip, independent of preview and export speeds.
struct ClipTrim: Codable, Equatable {
    let first: Int
    let last: Int

    func indices(in frameIndex: FrameIndex) -> ClosedRange<Int> {
        let limit = frameIndex.timestamps.count - 1
        let start = min(limit, max(0, first))
        return start...min(limit, max(start, last))
    }

    func timeRange(in clip: VideoClip) -> CMTimeRange {
        let range = indices(in: clip.frames)
        let frames = clip.frames.timestamps
        let end = frames.indices.contains(range.upperBound + 1) ? frames[range.upperBound + 1] : clip.videoRange.end
        return CMTimeRange(start: frames[range.lowerBound], end: end)
    }
}
