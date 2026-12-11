import AVFoundation
import CoreImage
import CoreGraphics

enum PreviewFrame {
    private static let context = CIContext(options: [.cacheIntermediates: false])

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
        let source = CIImage(cgImage: result.image)
        let masked = PlateRedaction.render(source, regions: masks, cover: cover)
        guard let image = context.createCGImage(masked, from: source.extent) else { throw MediaError.frameUnavailable }
        return image
    }
}
