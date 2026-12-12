import AVFoundation
import CoreImage
import CoreGraphics

enum PreviewFrame {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func image(in clip: VideoClip, at time: CMTime, masks: [CGRect] = [], cover: PlateCover = .mosaic) async throws -> CGImage {
        do {
            return try await image(in: clip.asset, at: time, masks: masks, cover: cover)
        } catch {
            try Task.checkCancellation()
            return try decodedImage(in: clip, at: time, masks: masks, cover: cover)
        }
    }

    static func image(
        in asset: AVAsset, at time: CMTime, masks: [CGRect] = [], cover: PlateCover = .mosaic
    ) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.apertureMode = .encodedPixels
        generator.maximumSize = CGSize(width: 2048, height: 2048)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let result = try await withTaskCancellationHandler {
            try await generator.image(at: time)
        } onCancel: {
            generator.cancelAllCGImageGeneration()
        }
        guard CMTimeCompare(result.actualTime, time) == 0 else { throw MediaError.frameUnavailable }
        if masks.isEmpty { return result.image }
        return try rendered(CIImage(cgImage: result.image), masks: masks, cover: cover)
    }

    private static func decodedImage(in clip: VideoClip, at time: CMTime, masks: [CGRect], cover: PlateCover) throws -> CGImage {
        let lookback = CMTime(value: 1, timescale: 2)
        let start = max(clip.videoRange.start, CMTimeSubtract(time, lookback))
        let decoder = try VideoDecoder(asset: clip.asset, track: clip.track, start: start)
        while true {
            try Task.checkCancellation()
            let image: CGImage? = try autoreleasepool {
                guard let frame = try decoder.next(), frame.pts <= time else { throw MediaError.frameUnavailable }
                guard frame.pts == time else { return nil }
                let oriented = CIImage(cvPixelBuffer: frame.pixels).oriented(clip.geometry.exifOrientation)
                let scale = min(1, 2048 / max(oriented.extent.width, oriented.extent.height))
                let preview = oriented.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                return try rendered(preview, masks: masks, cover: cover)
            }
            if let image { return image }
        }
    }

    private static func rendered(_ source: CIImage, masks: [CGRect], cover: PlateCover) throws -> CGImage {
        let masked = PlateRedaction.render(source, regions: masks, cover: cover)
        guard let image = context.createCGImage(masked, from: source.extent) else { throw MediaError.frameUnavailable }
        return image
    }
}
