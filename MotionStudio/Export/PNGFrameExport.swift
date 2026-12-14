import AVFoundation
import CoreVideo
import ImageIO
import UniformTypeIdentifiers

/// Encodes and verifies the 8-bit SDR pixels delivered by the edit compositor.
/// The JSON retains source and edited PTS separately, including variable cadence.
enum PNGFrameExport {
    struct Frame: Codable {
        let file: String
        let sourceTime: MediaTimestamp
        let editedTime: MediaTimestamp
    }

    enum PNGError: LocalizedError {
        case unreadablePixels, encode, pixelMismatch
        var errorDescription: String? {
            switch self {
            case .unreadablePixels: "PNG 저장에 사용할 프레임 픽셀을 읽을 수 없습니다."
            case .encode: "PNG 프레임을 인코딩할 수 없습니다."
            case .pixelMismatch: "PNG 무손실 픽셀 비교를 통과하지 못했습니다."
            }
        }
    }

    static func render(clip: VideoClip, appearance: VideoPhotoExport.Appearance, trim: ClipTrim?, colorPolicy: VideoPhotoExport.ColorPolicy,
                       to directory: URL, progress: @MainActor (TrackingProgress) -> Void) async throws {
        guard let description = try await clip.track.load(.formatDescriptions).first else { throw MediaError.unreadable }
        let tags = try colorPolicy.output(for: VideoFormat(description))
        let retiming = try await SpeedRetiming.make(clip: clip, appearance: appearance)
        let timed = try await retiming?.composition(for: clip)
        let asset: AVAsset = timed.map { $0.asset as AVAsset } ?? clip.asset
        let track: AVAssetTrack
        if timed != nil {
            guard let selected = try await asset.loadTracks(withMediaType: .video).first else { throw MediaError.noVideo }
            track = selected
        } else { track = clip.track }
        let edit = trim ?? .entire(clip.frames)
        let range = edit.timeRange(in: clip)
        let start = retiming?.targetTime(at: range.start) ?? range.start
        let end = retiming?.targetTime(at: range.end) ?? range.end
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: start, end: end)
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.alwaysCopiesSampleData = false
        output.videoComposition = VideoPhotoExport.composition(clip: clip, appearance: appearance, color: tags,
                                                               timedAsset: timed?.asset, timingTrack: timed?.trackID, retiming: retiming)
        guard reader.canAdd(output) else { throw MediaError.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? MediaError.readerFailed }
        defer { if reader.status == .reading { reader.cancelReading() } }
        let times = clip.frames.timestamps[edit.indices(in: clip.frames)]
        var manifest: [Frame] = []
        var fileIndex = 1
        let space = CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()
        for sourceTime in times {
            try Task.checkCancellation()
            let record: Frame = try autoreleasepool {
                guard let sample = output.copyNextSampleBuffer(), let pixels = CMSampleBufferGetImageBuffer(sample) else {
                    throw reader.error ?? MediaError.frameUnavailable
                }
                let actual = CMSampleBufferGetPresentationTimeStamp(sample)
                let expected = retiming?.targetTime(at: sourceTime) ?? sourceTime
                let equal = retiming?.matches(actual: actual, expected: expected, outputTimescale: actual.timescale) ?? (actual == expected)
                guard equal else { throw VideoPhotoExport.ExportError.timelineChanged }
                let name = String(format: "frame-%08d.png", fileIndex)
                try write(pixels, space: space, to: directory.appending(path: name))
                return Frame(file: name, sourceTime: MediaTimestamp(sourceTime), editedTime: MediaTimestamp(CMTimeSubtract(actual, start)))
            }
            manifest.append(record)
            await progress(TrackingProgress(processed: fileIndex, total: times.count))
            fileIndex += 1
        }
        guard output.copyNextSampleBuffer() == nil, reader.status == .completed else { throw VideoPhotoExport.ExportError.timelineChanged }
        let json = try JSONEncoder().encode(manifest)
        try json.write(to: directory.appending(path: "timestamps.json"), options: .atomic)
    }

    static func write(_ buffer: CVPixelBuffer, space: CGColorSpace, to url: URL) throws {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { throw PNGError.unreadablePixels }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let address = CVPixelBufferGetBaseAddress(buffer) else { throw PNGError.unreadablePixels }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let sourceStride = CVPixelBufferGetBytesPerRow(buffer), stride = width * 4
        let info = CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue))
        let source = Data(bytes: address, count: sourceStride * height)
        guard let provider = CGDataProvider(data: source as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: sourceStride, space: space, bitmapInfo: info, provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw PNGError.encode }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer), let file = CGImageSourceCreateWithURL(url as CFURL, nil),
              let decoded = CGImageSourceCreateImageAtIndex(file, 0, nil), decoded.width == width, decoded.height == height,
              let compared = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: stride,
                                       space: space, bitmapInfo: info.rawValue), let result = compared.data else { throw PNGError.pixelMismatch }
        compared.interpolationQuality = .none
        compared.draw(decoded, in: CGRect(x: 0, y: 0, width: width, height: height))
        let original = address.assumingMemoryBound(to: UInt8.self)
        let output = result.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            let a = original + y * sourceStride, b = output + y * stride
            for x in 0..<width {
                let offset = x * 4
                if a[offset] != b[offset] || a[offset + 1] != b[offset + 1] || a[offset + 2] != b[offset + 2] {
                    throw PNGError.pixelMismatch
                }
            }
        }
    }
}
