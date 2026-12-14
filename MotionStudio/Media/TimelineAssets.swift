import AVFoundation
import CoreGraphics

actor TimelineAssets {
    static let shared = TimelineAssets()
    private let images: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 90
        cache.totalCostLimit = 14 * 1024 * 1024
        return cache
    }()
    private var waveforms: [String: [Float]] = [:]

    func thumbnails(url: URL, start: CMTime, duration: CMTime, count: Int) async -> [CGImage] {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 144, height: 96)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 8)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 8)
        var output: [CGImage] = []
        for index in 0..<count {
            if Task.isCancelled { break }
            let fraction = (Double(index) + 0.5) / Double(count)
            let time = CMTimeAdd(start, CMTimeMultiplyByFloat64(duration, multiplier: fraction))
            let key = "\(url.path)@\(time.value)/\(time.timescale)" as NSString
            if let hit = images.object(forKey: key) { output.append(hit); continue }
            if let image = try? await generator.image(at: time).image {
                images.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
                output.append(image)
            }
        }
        return output
    }

    func waveform(url: URL, start: CMTime, duration: CMTime) async throws -> [Float] {
        let key = "\(url.path)@\(start.seconds):\(duration.seconds)"
        if let saved = waveforms[key] { return saved }
        let waveform = try await TimelineAssets.readWaveform(url: url, start: start, duration: duration)
        if waveforms.count >= 80 { waveforms.removeAll(keepingCapacity: true) }
        waveforms[key] = waveform
        return waveform
    }

    private static func readWaveform(url: URL, start: CMTime, duration: CMTime) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        guard duration.seconds > 0, let track = try await asset.loadTracks(withMediaType: .audio).first else { return [] }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.timeRange = CMTimeRange(start: start, duration: duration)
        guard reader.canAdd(output) else { throw MediaError.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? MediaError.readerFailed }
        defer { if reader.status == .reading { reader.cancelReading() } }
        let count = 160
        var peaks = [Float](repeating: 0, count: count)
        while true {
            try Task.checkCancellation()
            let read = try autoreleasepool {
                guard let sample = output.copyNextSampleBuffer() else { return false }
                guard let data = CMSampleBufferGetDataBuffer(sample),
                      let format = CMSampleBufferGetFormatDescription(sample),
                      let info = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else { return true }
                let rate = info.mSampleRate
                let channels = Int(info.mChannelsPerFrame)
                let bytes = CMBlockBufferGetDataLength(data)
                guard rate > 0, channels > 0, bytes > 0, bytes.isMultiple(of: MemoryLayout<Float>.stride) else { return true }
                var values = [Float](repeating: 0, count: bytes / MemoryLayout<Float>.stride)
                let status = values.withUnsafeMutableBytes { write in
                    CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: bytes, destination: write.baseAddress!)
                }
                guard status == kCMBlockBufferNoErr else { throw MediaError.readerFailed }
                let sampleTime = CMTimeSubtract(CMSampleBufferGetPresentationTimeStamp(sample), start).seconds
                guard sampleTime.isFinite else { return true }
                for index in stride(from: 0, to: values.count, by: channels) {
                    let position = sampleTime + Double(index / channels) / rate
                    let bin = min(count - 1, max(0, Int(position / duration.seconds * Double(count))))
                    for channel in 0..<min(channels, values.count - index) where values[index + channel].isFinite {
                        peaks[bin] = max(peaks[bin], min(1, abs(values[index + channel])))
                    }
                }
                return true
            }
            if !read { break }
        }
        return peaks
    }
}
