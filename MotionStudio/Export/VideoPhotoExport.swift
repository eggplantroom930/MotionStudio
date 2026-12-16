import AVFoundation
import CoreImage
import CoreVideo

enum VideoPhotoExport {
    enum Resolution: String, CaseIterable, Identifiable {
        case source = "원본", hd = "1920 × 1080", uhd = "3840 × 2160", sixK = "6000 × 4000"
        var id: Self { self }
        var size: CGSize? {
            switch self {
            case .source: nil
            case .hd: CGSize(width: 1920, height: 1080)
            case .uhd: CGSize(width: 3840, height: 2160)
            case .sixK: CGSize(width: 6000, height: 4000)
            }
        }
    }

    enum Cadence: Int, CaseIterable, Identifiable {
        case source = 0, fps24 = 24, fps25 = 25, fps30 = 30, fps50 = 50, fps60 = 60
        var id: Self { self }
        var label: String { self == .source ? "원본 프레임 간격" : "\(rawValue) fps" }
        var frameDuration: CMTime? { self == .source ? nil : CMTime(value: 1, timescale: CMTimeScale(rawValue)) }
    }

    enum Container: String, CaseIterable, Identifiable {
        case mov, mp4
        var id: Self { self }
        var fileType: AVFileType { self == .mov ? .mov : .mp4 }
    }

    enum ExportError: LocalizedError {
        case unsupported
        case unsupportedColor
        case bitDepthUnknown(String)
        case colorConversionRequired(depth: Int, hdr: Bool)
        case rec709Required
        case formatChanged
        case colorChanged(expected: String, actual: String)
        case timelineChanged
        case failed

        var errorDescription: String? {
            switch self {
            case .unsupported: "이 해상도나 코덱의 편집본을 저장할 수 없습니다."
            case .unsupportedColor: "입력 영상의 색 형식이 바뀝니다. Rec.709 호환 저장을 선택해 주세요."
            case .bitDepthUnknown(let codec): "\(codec) 영상의 원본 비트 심도를 확인하지 못했습니다. Rec.709 호환 저장 또는 원본 파일 복사를 선택해 주세요."
            case let .colorConversionRequired(depth, hdr):
                "이 영상은 \(depth)비트 \(hdr ? "HDR" : "SDR")입니다. 편집본 저장에는 Rec.709 8비트 변환을 선택해 주세요."
            case .rec709Required: "이 영상은 xvYCC 전달 함수를 사용합니다. 편집본은 Rec.709 호환 저장을 선택하세요."
            case .formatChanged: "내보낸 영상의 해상도 또는 오디오 구성이 달라져 저장을 중단했습니다."
            case let .colorChanged(expected, actual): "색 정보 검증에 실패했습니다.\n기대값 \(expected)\n출력값 \(actual)"
            case .timelineChanged: "내보낸 영상의 프레임 시각이 달라져 저장을 중단했습니다."
            case .failed: "사진 앱에 저장할 영상 파일을 만들 수 없습니다."
            }
        }
    }

    enum ColorPolicy {
        case original, rec709

        func output(for source: VideoFormat) throws -> ColorTags {
            switch self {
            case .original:
                guard let depth = source.bitsPerComponent else { throw ExportError.bitDepthUnknown(source.codec) }
                guard depth == 8, !source.isHDR else { throw ExportError.colorConversionRequired(depth: depth, hdr: source.isHDR) }
                guard !source.needsRec709ForEditedExport else { throw ExportError.rec709Required }
                return ColorTags(primaries: source.colorPrimaries, transfer: source.transferFunction, matrix: source.yCbCrMatrix)
            case .rec709:
                return ColorTags(
                    primaries: kCVImageBufferColorPrimaries_ITU_R_709_2 as String,
                    transfer: kCVImageBufferTransferFunction_ITU_R_709_2 as String,
                    matrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String
                )
            }
        }
    }

    struct ColorTags {
        let primaries: String?
        let transfer: String?
        let matrix: String?

        func matches(_ output: VideoFormat) -> Bool {
            output.supportsEditedExport
                && (primaries == nil || primaries == output.colorPrimaries)
                && (transfer == nil || transfer == output.transferFunction)
                && (matrix == nil || matrix == output.yCbCrMatrix)
        }

        var summary: String { [primaries, transfer, matrix].map { $0 ?? "미표기" }.joined(separator: " / ") }
    }

    struct Appearance {
        let plates: PlateTrackResult?
        let cover: PlateCover
        var tracking: TrackingPreview? = nil
        var lockStrength: Double = 0
        var zoom: CGFloat = 1
        var speedStrength: Double = 0
        var speedMode: SpeedAnalysisMode = .light
        var speedTracking: TrackingPreview?
        var motionBlur = MotionBlurSettings()
        var blurCamera: CameraStabilization?
        var edges: StabilizationEdges = .black
        var framing = StabilizationFraming()
        var cameraMotion: CameraStabilization?
        var cameraStrength: Double = 1
        var cinematicPlan: CinematicPlan?
        var cinematicZoomLimit: CGFloat = CinematicPlan.defaultLimit
        var resolution: Resolution = .source
        var cadence: Cadence = .source

        var viewport: StabilizationViewport {
            .init(zoom: zoom, edges: edges)
        }

        var blurEffect: MotionBlurEffect {
            .init(settings: motionBlur, tracking: tracking ?? speedTracking, camera: blurCamera ?? cameraMotion)
        }
    }

    static func composition(
        clip: VideoClip, appearance: Appearance, preview: Bool = false, previewQuality: PreviewFrame.Quality = .auto, color: ColorTags? = nil,
        timedAsset: AVAsset? = nil, timingTrack: CMPersistentTrackID? = nil, retiming: SpeedRetiming? = nil
    ) -> AVMutableVideoComposition {
        let frames = clip.frames
        let viewport = appearance.viewport
        let targetSize = preview ? nil : appearance.resolution.size
        let composition = AVMutableVideoComposition(asset: timedAsset ?? clip.asset) { request in
            let time = retiming?.sourceTime(at: request.compositionTime) ?? request.compositionTime
            guard time.isNumeric else {
                request.finish(with: ExportError.timelineChanged)
                return
            }

            let source = request.sourceImage
            let index = frames.index(atOrBefore: time)
            let regions = appearance.plates?.masks(at: index) ?? []
            let layers = appearance.plates?.layers(at: index) ?? []
            let redacted = PlateRedaction.render(source, regions: regions, cover: appearance.cover,
                                               layers: layers, sourceSize: clip.geometry.displaySize)
            let masked = appearance.blurEffect.apply(to: redacted, at: time,
                spacing: MotionBlurEffect.spacing(at: index, in: frames.timestamps))
            if let plan = appearance.cinematicPlan {
                let transform = plan.transform(at: time, zoomLimit: appearance.cinematicZoomLimit)
                let result = renderSourceViewport(masked, transform: transform)
                request.finish(with: sized(result, to: targetSize), context: nil)
                return
            }
            let lock = appearance.tracking?.frame(at: time, strength: appearance.lockStrength,
                                                    cropMargin: viewport.cropMargin, framing: appearance.framing,
                                                    zoom: viewport.zoom)?.translation ?? .zero
            let offset = appearance.cameraMotion?.translation(at: time, strength: appearance.cameraStrength,
                                                              margin: viewport.cropMargin, framing: appearance.framing) ?? lock
            let output = renderViewport(masked, transform: viewport.transform(translation: offset), edges: viewport.edges)
            request.finish(with: sized(output, to: targetSize), context: nil)
        }
        composition.renderSize = targetSize ?? clip.geometry.displaySize
        if !preview, let duration = appearance.cadence.frameDuration {
            composition.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid
            composition.frameDuration = duration
        } else { composition.sourceTrackIDForFrameTiming = timingTrack ?? clip.track.trackID }
        if preview {
            let edge = previewQuality.edge(for: composition.renderSize, automatic: 960)
            composition.renderScale = Float(min(1, edge / max(composition.renderSize.width, composition.renderSize.height)))
        }
        if let color {
            composition.colorPrimaries = color.primaries
            composition.colorTransferFunction = color.transfer
            composition.colorYCbCrMatrix = color.matrix
        }
        return composition
    }

    static func renderSourceViewport(_ image: CIImage, transform: ViewportTransform) -> CIImage {
        guard transform.translation != .zero || transform.zoom != 1 else { return image }
        let extent = image.extent
        return image.transformed(by: transform.coreImageTransform(in: extent)).cropped(to: extent)
    }

    private static func sized(_ image: CIImage, to size: CGSize?) -> CIImage {
        guard let size, size != image.extent.size else { return image }
        let extent = image.extent
        let scale = max(size.width / extent.width, size.height / extent.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let translation = CGAffineTransform(translationX: size.width / 2 - scaled.extent.midX,
                                            y: size.height / 2 - scaled.extent.midY)
        return scaled.transformed(by: translation).cropped(to: CGRect(origin: .zero, size: size))
    }

    static func render(
        clip: VideoClip, appearance: Appearance, colorPolicy: ColorPolicy = .original,
        container: Container = .mov, trim: ClipTrim? = nil, to destination: URL,
        progress: @escaping @MainActor (ExportProgress) -> Void = { _ in }
    ) async throws {
        let inputFormats = try await clip.track.load(.formatDescriptions).map(VideoFormat.init)
        guard let format = inputFormats.first else { throw ExportError.unsupported }
        if case .original = colorPolicy, !inputFormats.allSatisfy({ $0 == format }) { throw ExportError.unsupportedColor }
        let color = try colorPolicy.output(for: format)
        let retiming = try await SpeedRetiming.make(clip: clip, appearance: appearance)
        let timed = try await retiming?.composition(for: clip)
        let exportAsset: AVAsset = timed.map { $0.asset as AVAsset } ?? clip.asset
        let outputSize = appearance.resolution.size ?? clip.geometry.displaySize
        let preset = max(outputSize.width, outputSize.height) > 4096
            ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality
        guard let exporter = AVAssetExportSession(asset: exportAsset, presetName: preset),
              exporter.supportedFileTypes.contains(container.fileType) else {
            throw ExportError.unsupported
        }

        exporter.videoComposition = composition(
            clip: clip, appearance: appearance, color: color, timedAsset: timed?.asset,
            timingTrack: timed?.trackID, retiming: retiming
        )
        if retiming != nil { exporter.audioTimePitchAlgorithm = .spectral }
        if let trim {
            let range = trim.timeRange(in: clip)
            let start = retiming?.targetTime(at: range.start) ?? range.start
            let end = retiming?.targetTime(at: range.end) ?? range.end
            guard start.isNumeric, end.isNumeric, end > start else { throw ExportError.timelineChanged }
            exporter.timeRange = CMTimeRange(start: start, end: end)
        }
        exporter.outputURL = destination
        exporter.outputFileType = container.fileType
        try await ExportProgress.run(exporter, stage: .rendering, progress: progress)
        guard exporter.status == .completed else { throw exporter.error ?? ExportError.failed }
        try await verify(destination, against: clip, color: color, retiming: retiming, trim: trim,
                         size: outputSize, cadence: appearance.cadence)
        try Task.checkCancellation()
        await progress(.completed)
    }

    static func renderViewport(_ image: CIImage, transform: ViewportTransform, edges: StabilizationEdges) -> CIImage {
        guard transform.translation != .zero || transform.zoom != 1 else { return image }
        let extent = image.extent
        let affine = transform.coreImageTransform(in: extent)
        let foreground = image.transformed(by: affine)
        if edges == .fill {
            let radius = ViewportTransform.edgeSoftness(for: foreground.extent, in: extent)
            if radius == 0 { return foreground.cropped(to: extent) }
            var backdrop = image.clampedToExtent().transformed(by: affine)
            let tiles = ViewportTransform.reflectedTiles(around: foreground.extent, covering: extent.insetBy(dx: -radius * 3, dy: -radius * 3))
            for tile in tiles {
                let reflected = foreground.transformed(by: tile.transform(from: foreground.extent))
                backdrop = reflected.composited(over: backdrop)
            }
            let softened = foreground.composited(over: backdrop).applyingGaussianBlur(sigma: radius)
            return foreground.composited(over: softened).cropped(to: extent)
        }
        let background = CIImage(color: .black).cropped(to: extent)
        return foreground.composited(over: background).cropped(to: extent)
    }

    private static func verify(_ url: URL, against clip: VideoClip, color: ColorTags, retiming: SpeedRetiming?, trim: ClipTrim?,
                               size expectedSize: CGSize, cadence: Cadence) async throws {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ExportError.formatChanged
        }
        let (size, orientation, range) = try await track.load(.naturalSize, .preferredTransform, .timeRange)
        let outputSize = CGRect(origin: .zero, size: size).applying(orientation).size
        let hasAudio = try await !asset.loadTracks(withMediaType: .audio).isEmpty
        let expectsAudio: Bool
        if let trim, clip.metadata.hasAudio {
            let kept = trim.timeRange(in: clip)
            var intersectsAudio = false
            for audio in try await clip.asset.loadTracks(withMediaType: .audio) {
                let range = try await audio.load(.timeRange)
                if CMTimeRangeGetIntersection(kept, otherRange: range).duration > .zero {
                    intersectsAudio = true
                    break
                }
            }
            expectsAudio = intersectsAudio
        } else { expectsAudio = clip.metadata.hasAudio }
        guard outputSize == expectedSize, !expectsAudio || hasAudio, clip.metadata.hasAudio || !hasAudio else {
            throw ExportError.formatChanged
        }
        let outputFormats = try await track.load(.formatDescriptions).map(VideoFormat.init)
        guard !outputFormats.isEmpty, outputFormats.allSatisfy(color.matches) else {
            let actual = outputFormats.map {
                "\($0.bitsPerComponent.map(String.init) ?? "미표기")-bit "
                    + ColorTags(primaries: $0.colorPrimaries, transfer: $0.transferFunction, matrix: $0.yCbCrMatrix).summary
            }.joined(separator: ", ")
            throw ExportError.colorChanged(expected: "8-bit \(color.summary)", actual: actual.isEmpty ? "미표기" : actual)
        }
        let output = try FrameIndex.read(asset: asset, track: track, range: range).timestamps
        if let frameDuration = cadence.frameDuration {
            let selected = (trim ?? .entire(clip.frames)).timeRange(in: clip)
            let begin = retiming?.targetTime(at: selected.start) ?? selected.start
            let end = retiming?.targetTime(at: selected.end) ?? selected.end
            let selectedSeconds = CMTimeSubtract(end, begin).seconds
            let tolerance = frameDuration.seconds / 2
            guard abs(Double(output.count) * frameDuration.seconds - selectedSeconds) <= frameDuration.seconds * 1.05,
                  zip(output, output.dropFirst()).allSatisfy({ pair in
                      abs(CMTimeSubtract(pair.1, pair.0).seconds - frameDuration.seconds) <= max(0.00005, tolerance * 0.05)
                  }) else { throw ExportError.timelineChanged }
            return
        }
        let frames = clip.frames.timestamps
        let keptFrames = trim.map { frames[$0.indices(in: clip.frames)] } ?? frames[...]
        let source = keptFrames.map { retiming?.targetTime(at: $0) ?? $0 }
        guard output.count == source.count, zip(output, source).allSatisfy({ a, b in
            let actual = CMTimeSubtract(a, output[0])
            let expected = CMTimeSubtract(b, source[0])
            if let retiming { return retiming.matches(actual: actual, expected: expected, outputTimescale: a.timescale) }
            return CMTimeCompare(actual, expected) == 0
        }) else {
            throw ExportError.timelineChanged
        }
    }
}
