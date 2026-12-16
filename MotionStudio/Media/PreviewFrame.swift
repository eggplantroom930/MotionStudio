import AVFoundation
import CoreImage
import CoreGraphics

enum PreviewFrame {
    enum Quality: String, CaseIterable, Identifiable {
        case auto = "Auto", full = "Full", half = "1/2", quarter = "1/4", eighth = "1/8"
        var id: Self { self }

        func edge(for size: CGSize, automatic: CGFloat) -> CGFloat {
            let source = max(size.width, size.height)
            switch self {
            case .auto: return min(source, automatic)
            case .full: return source
            case .half: return source / 2
            case .quarter: return source / 4
            case .eighth: return source / 8
            }
        }
    }

    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func applyingBlur(to image: CGImage, effect: MotionBlurEffect, at time: CMTime, spacing: Double) async -> CGImage {
        guard effect.settings.enabled else { return image }
        let input = CIImage(cgImage: image)
        let blurred = effect.apply(to: input, at: time, spacing: spacing)
        return context.createCGImage(blurred, from: input.extent) ?? image
    }

    static func image(in clip: VideoClip, at time: CMTime, masks: [CGRect] = [], cover: PlateCover = .mosaic,
                      quality: Quality = .auto, layers: [PrivacyLayer] = []) async throws -> CGImage {
        let edge = max(1, quality.edge(for: clip.geometry.displaySize, automatic: 2048))
        do {
            return try await image(in: clip.asset, at: time, masks: masks, cover: cover, maximumEdge: edge, layers: layers, sourceSize: clip.geometry.displaySize)
        } catch {
            try Task.checkCancellation()
            return try decodedImage(in: clip, at: time, masks: masks, cover: cover, maximumEdge: edge, layers: layers)
        }
    }

    static func image(
        in asset: AVAsset, at time: CMTime, masks: [CGRect] = [], cover: PlateCover = .mosaic, maximumEdge: CGFloat = 2048,
        layers: [PrivacyLayer] = [], sourceSize: CGSize? = nil
    ) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.apertureMode = .encodedPixels
        generator.maximumSize = CGSize(width: maximumEdge, height: maximumEdge)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let result = try await withTaskCancellationHandler {
            try await generator.image(at: time)
        } onCancel: {
            generator.cancelAllCGImageGeneration()
        }
        guard CMTimeCompare(result.actualTime, time) == 0 else { throw MediaError.frameUnavailable }
        if masks.isEmpty && layers.isEmpty { return result.image }
        return try rendered(CIImage(cgImage: result.image), masks: masks, cover: cover, layers: layers, sourceSize: sourceSize ?? CGSize(width: result.image.width, height: result.image.height))
    }

    private static func decodedImage(in clip: VideoClip, at time: CMTime, masks: [CGRect], cover: PlateCover, maximumEdge: CGFloat, layers: [PrivacyLayer]) throws -> CGImage {
        let lookback = CMTime(value: 1, timescale: 2)
        let start = max(clip.videoRange.start, CMTimeSubtract(time, lookback))
        let decoder = try VideoDecoder(asset: clip.asset, track: clip.track, start: start)
        while true {
            try Task.checkCancellation()
            let image: CGImage? = try autoreleasepool {
                guard let frame = try decoder.next(), frame.pts <= time else { throw MediaError.frameUnavailable }
                guard frame.pts == time else { return nil }
                let oriented = CIImage(cvPixelBuffer: frame.pixels).oriented(clip.geometry.exifOrientation)
                let scale = min(1, maximumEdge / max(oriented.extent.width, oriented.extent.height))
                let preview = oriented.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                return try rendered(preview, masks: masks, cover: cover, layers: layers, sourceSize: clip.geometry.displaySize)
            }
            if let image { return image }
        }
    }

    static func applyingPrivacy(to original: CGImage, masks: [CGRect], cover: PlateCover, layers: [PrivacyLayer],
                                sourceSize: CGSize) async throws -> CGImage {
        guard !masks.isEmpty || !layers.isEmpty else { return original }
        try Task.checkCancellation()
        return try rendered(CIImage(cgImage: original), masks: masks, cover: cover, layers: layers, sourceSize: sourceSize)
    }

    private static func rendered(_ source: CIImage, masks: [CGRect], cover: PlateCover, layers: [PrivacyLayer], sourceSize: CGSize) throws -> CGImage {
        let masked = PlateRedaction.render(source, regions: masks, cover: cover, layers: layers, sourceSize: sourceSize)
        guard let image = context.createCGImage(masked, from: source.extent) else { throw MediaError.frameUnavailable }
        return image
    }
}
