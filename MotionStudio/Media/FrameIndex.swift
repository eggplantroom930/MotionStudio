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
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw MediaError.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? MediaError.readerFailed }
        defer {
            if reader.status == .reading { reader.cancelReading() }
        }

        var timestamps: [CMTime] = []
        while true {
            try Task.checkCancellation()
            let batch: [CMTime]? = try autoreleasepool {
                guard let sample = output.copyNextSampleBuffer() else { return nil }
                let count = CMSampleBufferGetNumSamples(sample)
                if count == 0 { return [] }
                let presentation = CMSampleBufferGetOutputPresentationTimeStamp(sample)
                if count == 1 { return [presentation] }

                // Apply the buffer's output timing adjustment to each sample.
                let offset = CMTimeSubtract(presentation, CMSampleBufferGetPresentationTimeStamp(sample))
                return try (0..<count).map { index in
                    var timing = CMSampleTimingInfo()
                    let status = CMSampleBufferGetSampleTimingInfo(sample, at: index, timingInfoOut: &timing)
                    guard status == noErr else { throw MediaError.invalidFrameTiming }
                    return CMTimeAdd(timing.presentationTimeStamp, offset)
                }
            }
            guard let batch else { break }
            guard batch.allSatisfy({ $0.isNumeric }) else { throw MediaError.invalidFrameTiming }
            timestamps.append(contentsOf: batch.filter { range.containsTime($0) })
        }
        guard reader.status == .completed else { throw reader.error ?? MediaError.readerFailed }
        return try FrameIndex(timestamps)
    }
}
