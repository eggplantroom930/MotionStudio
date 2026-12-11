import AVFoundation

struct FrameIndex {
    let timestamps: [CMTime]

    init(_ timestamps: [CMTime]) throws {
        guard !timestamps.isEmpty else { throw MediaError.noPresentationFrames }
        guard timestamps.allSatisfy({ $0.isNumeric }) else {
            throw MediaError.invalidFrameTiming
        }
        let sorted = timestamps.sorted { CMTimeCompare($0, $1) < 0 }
        guard !zip(sorted, sorted.dropFirst()).contains(where: { CMTimeCompare($0.0, $0.1) == 0 }) else {
            throw MediaError.duplicatePresentationTime
        }
        self.timestamps = sorted
    }

    func index(atOrBefore time: CMTime) -> Int {
        var lowerBound = 0
        var upperBound = timestamps.count
        while lowerBound < upperBound {
            let middle = lowerBound + (upperBound - lowerBound) / 2
            if CMTimeCompare(timestamps[middle], time) <= 0 {
                lowerBound = middle + 1
            } else {
                upperBound = middle
            }
        }
        return max(0, lowerBound - 1)
    }

    static func read(asset: AVAsset, track: AVAssetTrack, range: CMTimeRange) throws -> FrameIndex {
        // Compressed samples can be timestamped in the media timeline before
        // the container's edit list. Decoded samples match playback and seek.
        let decoder = try VideoDecoder(asset: asset, track: track, start: range.start)
        var timestamps: [CMTime] = []
        while true {
            try Task.checkCancellation()
            let timestamp = try autoreleasepool {
                try decoder.next()?.pts
            }
            guard let timestamp else { break }
            guard timestamp.isNumeric else { throw MediaError.invalidFrameTiming }
            if range.containsTime(timestamp) { timestamps.append(timestamp) }
        }
        return try FrameIndex(timestamps)
    }
}
