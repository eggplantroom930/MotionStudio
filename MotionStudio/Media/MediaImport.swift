import AVFoundation
import Foundation

enum MediaImport {
    static func open(_ source: URL) async throws -> VideoClip {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MotionStudio", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let destination = directory.appendingPathComponent(source.lastPathComponent)
        do {
            try copyOriginal(source, to: destination)
            try Task.checkCancellation()
            return try await analyze(destination, directory: directory)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    private static func copyOriginal(_ source: URL, to destination: URL) throws {
        let accessed = source.startAccessingSecurityScopedResource()
        defer {
            if accessed { source.stopAccessingSecurityScopedResource() }
        }

        let directory = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { url in
            do {
                let fileSize = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                let capacity = try directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                    .volumeAvailableCapacityForImportantUsage
                if let fileSize, let capacity, Int64(fileSize) > capacity {
                    throw MediaError.insufficientStorage
                }
                try FileManager.default.copyItem(at: url, to: destination)
            } catch {
                copyError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let copyError { throw copyError }
    }

    private static func analyze(_ url: URL, directory: URL) async throws -> VideoClip {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else { throw MediaError.noVideo }
        guard tracks.count == 1 else { throw MediaError.multipleVideoTracks }
        guard try await asset.load(.isPlayable) else { throw MediaError.unreadable }

        let (transform, range, rate, formats) = try await track.load(
            .preferredTransform, .timeRange, .nominalFrameRate, .formatDescriptions
        )
        guard let format = formats.first else { throw MediaError.unreadable }
        let dimensions = CMVideoFormatDescriptionGetDimensions(format)
        let geometry = try VideoGeometry(
            encodedSize: CGSize(width: Int(dimensions.width), height: Int(dimensions.height)),
            preferredTransform: transform
        )

        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw MediaError.invalidFrameTiming }
        let hasAudio = try await !asset.loadTracks(withMediaType: .audio).isEmpty
        let frames = try FrameIndex.read(asset: asset, track: track, range: range)
        let metadata = VideoMetadata(
            fileName: url.lastPathComponent,
            width: Int(dimensions.width),
            height: Int(dimensions.height),
            displayWidth: Int(geometry.displaySize.width),
            displayHeight: Int(geometry.displaySize.height),
            durationSeconds: duration,
            nominalFrameRate: rate.isFinite && rate > 0 ? Double(rate) : nil,
            codec: fourCC(CMFormatDescriptionGetMediaSubType(format)),
            bitsPerComponent: (CMFormatDescriptionGetExtension(format, extensionKey: "BitsPerComponent" as CFString) as? NSNumber)?.intValue,
            colorPrimaries: CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String,
            transferFunction: CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String,
            yCbCrMatrix: CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_YCbCrMatrix) as? String,
            hasAudio: hasAudio
        )
        return VideoClip(
            asset: asset, track: track, directory: directory,
            metadata: metadata, geometry: geometry, frames: frames
        )
    }

    private static func fourCC(_ value: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
        return String(bytes: bytes, encoding: .ascii) ?? String(format: "0x%08X", value)
    }
}
