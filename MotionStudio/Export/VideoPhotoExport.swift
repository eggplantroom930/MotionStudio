import AVFoundation
import CoreImage

enum VideoPhotoExport {
    enum ExportError: LocalizedError {
        case unsupported
        case unsupportedColor
        case formatChanged
        case colorChanged
        case timelineChanged
        case failed

        var errorDescription: String? {
            switch self {
            case .unsupported: "이 해상도나 코덱의 편집본을 저장할 수 없습니다."
            case .unsupportedColor: "편집본 저장에는 비트 심도를 확인할 수 있는 8비트 SDR 영상이 필요합니다."
            case .formatChanged: "내보낸 영상의 해상도 또는 오디오 구성이 달라져 저장을 중단했습니다."
            case .colorChanged: "내보낸 영상의 비트 심도 또는 색 정보가 달라져 저장을 중단했습니다."
            case .timelineChanged: "내보낸 영상의 프레임 시각이 달라져 저장을 중단했습니다."
            case .failed: "사진 앱에 저장할 영상 파일을 만들 수 없습니다."
            }
        }
    }

    struct Appearance {
        let plates: PlateTrackResult?
        let cover: PlateCover
        var tracking: TrackingPreview? = nil
        var lockStrength: Double = 0
        var zoom: CGFloat = 1
    }

    static func composition(
        clip: VideoClip, appearance: Appearance, preview: Bool = false, format: VideoFormat? = nil
    ) -> AVMutableVideoComposition {
        let frames = clip.frames
        let composition = AVMutableVideoComposition(asset: clip.asset) { request in
            let time = request.compositionTime
            guard time.isNumeric else {
                request.finish(with: ExportError.timelineChanged)
                return
            }

            let source = request.sourceImage
            let index = frames.index(atOrBefore: time)
            let regions = appearance.plates?.masks(at: index) ?? []
            let masked = PlateRedaction.render(source, regions: regions, cover: appearance.cover)
            let offset = appearance.tracking?.frame(at: time, strength: appearance.lockStrength)?.translation ?? .zero
            let output = transform(masked, translation: offset, zoom: appearance.zoom)
            request.finish(with: output, context: nil)
        }
        composition.renderSize = clip.geometry.displaySize
        composition.sourceTrackIDForFrameTiming = clip.track.trackID
        if preview {
            composition.renderScale = Float(min(1, 2048 / max(composition.renderSize.width, composition.renderSize.height)))
        }
        if let format {
            composition.colorPrimaries = format.colorPrimaries
            composition.colorTransferFunction = format.transferFunction
            composition.colorYCbCrMatrix = format.yCbCrMatrix
        }
        return composition
    }

    static func render(clip: VideoClip, appearance: Appearance, to destination: URL) async throws {
        let inputFormats = try await clip.track.load(.formatDescriptions).map(VideoFormat.init)
        guard let format = inputFormats.first, format.supportsEditedExport,
              inputFormats.allSatisfy({ $0 == format }) else {
            throw ExportError.unsupportedColor
        }
        let preset = max(clip.metadata.displayWidth, clip.metadata.displayHeight) > 4096
            ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality
        guard let exporter = AVAssetExportSession(asset: clip.asset, presetName: preset),
              exporter.supportedFileTypes.contains(.mov) else {
            throw ExportError.unsupported
        }

        exporter.videoComposition = composition(clip: clip, appearance: appearance, format: format)
        exporter.outputURL = destination
        exporter.outputFileType = .mov
        await withTaskCancellationHandler {
            await exporter.export()
        } onCancel: {
            exporter.cancelExport()
        }
        try Task.checkCancellation()
        guard exporter.status == .completed else { throw exporter.error ?? ExportError.failed }
        try await verify(destination, against: clip, format: format)
    }

    private static func transform(_ image: CIImage, translation: CGVector, zoom: CGFloat) -> CIImage {
        guard translation != .zero || zoom != 1 else { return image }
        let extent = image.extent
        let transform = CGAffineTransform(
            a: zoom, b: 0, c: 0, d: zoom,
            tx: extent.midX * (1 - zoom) + translation.dx * zoom * extent.width,
            ty: extent.midY * (1 - zoom) - translation.dy * zoom * extent.height
        )
        let background = CIImage(color: .black).cropped(to: extent)
        return image.transformed(by: transform).composited(over: background).cropped(to: extent)
    }

    private static func verify(_ url: URL, against clip: VideoClip, format: VideoFormat) async throws {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ExportError.formatChanged
        }
        let (size, orientation, range) = try await track.load(.naturalSize, .preferredTransform, .timeRange)
        let outputSize = CGRect(origin: .zero, size: size).applying(orientation).size
        let hasAudio = try await !asset.loadTracks(withMediaType: .audio).isEmpty
        guard outputSize == clip.geometry.displaySize, hasAudio == clip.metadata.hasAudio else {
            throw ExportError.formatChanged
        }
        let outputFormats = try await track.load(.formatDescriptions).map(VideoFormat.init)
        guard !outputFormats.isEmpty, outputFormats.allSatisfy({ $0.preservesColor(of: format) }) else {
            throw ExportError.colorChanged
        }
        let output = try FrameIndex.read(asset: asset, track: track, range: range).timestamps
        let source = clip.frames.timestamps
        guard output.count == source.count, zip(output, source).allSatisfy({ a, b in
            CMTimeCompare(CMTimeSubtract(a, output[0]), CMTimeSubtract(b, source[0])) == 0
        }) else {
            throw ExportError.timelineChanged
        }
    }
}
