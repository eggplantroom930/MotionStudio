import AVFoundation
import CoreVideo

/// A sequential source-resolution decoder for indexing and analysis.
final class VideoDecoder {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput

    init(asset: AVAsset, track: AVAssetTrack, start: CMTime) throws {
        reader = try AVAssetReader(asset: asset)
        output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        output.alwaysCopiesSampleData = false
        reader.timeRange = CMTimeRange(start: start, duration: .positiveInfinity)
        guard reader.canAdd(output) else { throw MediaError.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? MediaError.readerFailed }
    }

    func next() throws -> (pixels: CVPixelBuffer, pts: CMTime)? {
        while let sample = output.copyNextSampleBuffer() {
            if CMSampleBufferGetNumSamples(sample) == 0 { continue }
            guard let pixels = CMSampleBufferGetImageBuffer(sample) else { throw MediaError.readerFailed }
            return (pixels, CMSampleBufferGetOutputPresentationTimeStamp(sample))
        }
        guard reader.status == .completed else { throw reader.error ?? MediaError.readerFailed }
        return nil
    }

    deinit {
        if reader.status == .reading { reader.cancelReading() }
    }
}
