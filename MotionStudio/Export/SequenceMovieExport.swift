import AVFoundation

/// Assembles one video/audio lane without a second encode. Time ranges are in
/// source time, while `gap` and the running insertion point are timeline times.
enum SequenceMovieExport {
    struct Segment {
        let url: URL
        var range: CMTimeRange?
        var frameTimes: [CMTime]?
        var gap = CMTime.zero
    }

    enum AssemblyError: LocalizedError {
        case incompatible, verification, noVideo, cancelled
        var errorDescription: String? {
            switch self {
            case .incompatible: "이 타임라인을 스트림 복사하려면 컷들의 해상도, 코덱, 방향과 색 형식이 같아야 합니다. 호환 편집본 또는 개별 컷 저장을 선택하세요."
            case .verification: "전체 영상의 프레임 시각 또는 오디오 구성이 달라져 저장을 중단했습니다."
            case .noVideo: "타임라인에 저장할 영상이 없습니다."
            case .cancelled: "전체 영상 저장을 취소했습니다."
            }
        }
    }

    static func assemble(_ segments: [Segment], tailGap: CMTime = .zero, container: VideoPhotoExport.Container = .mov,
                         to destination: URL) async throws {
        guard !segments.isEmpty else { throw AssemblyError.noVideo }
        let composition = AVMutableComposition()
        composition.naturalTimeScale = 600_000
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw AssemblyError.noVideo
        }
        var expected: [CMTime] = []
        var position = CMTime.zero
        var reference: (size: CGSize, transform: CGAffineTransform, format: VideoFormat)?
        var audioRange: CMTimeRange?
        var assets: [AVURLAsset] = []
        for segment in segments {
            try Task.checkCancellation()
            let asset = AVURLAsset(url: segment.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            assets.append(asset)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw AssemblyError.noVideo }
            let (size, transform, range, descriptions) = try await track.load(.naturalSize, .preferredTransform, .timeRange, .formatDescriptions)
            guard let first = descriptions.first else { throw AssemblyError.incompatible }
            let format = VideoFormat(first)
            if let reference {
                guard reference.size == size, reference.transform == transform, reference.format == format else { throw AssemblyError.incompatible }
            } else {
                reference = (size, transform, format)
                video.preferredTransform = transform
            }
            let kept = segment.range ?? range
            if segment.gap > .zero { position = CMTimeAdd(position, segment.gap) }
            try video.insertTimeRange(kept, of: track, at: position)
            let timestamps = try segment.frameTimes ?? FrameIndex.read(asset: asset, track: track, range: kept).timestamps
            expected.append(contentsOf: timestamps.map { CMTimeAdd(position, CMTimeSubtract($0, kept.start)) })
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            guard audioTracks.count <= 1 else { throw AssemblyError.incompatible }
            if let originalAudio = audioTracks.first {
                let audible = CMTimeRangeGetIntersection(kept, otherRange: try await originalAudio.load(.timeRange))
                if audible.duration > .zero {
                    let targetStart = CMTimeAdd(position, CMTimeSubtract(audible.start, kept.start))
                    try audio.insertTimeRange(audible, of: originalAudio, at: targetStart)
                    let inserted = CMTimeRange(start: targetStart, duration: audible.duration)
                    audioRange = audioRange.map { CMTimeRangeGetUnion($0, otherRange: inserted) } ?? inserted
                }
            }
            position = CMTimeAdd(position, kept.duration)
        }
        if audioRange == nil { composition.removeTrack(audio) }
        if tailGap > .zero { composition.insertEmptyTimeRange(CMTimeRange(start: position, duration: tailGap)) }
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough),
              exporter.supportedFileTypes.contains(container.fileType) else { throw AssemblyError.incompatible }
        exporter.outputURL = destination
        exporter.outputFileType = container.fileType
        await withTaskCancellationHandler {
            await exporter.export()
        } onCancel: { exporter.cancelExport() }
        try Task.checkCancellation()
        _ = assets.count
        guard exporter.status == .completed else { throw exporter.error ?? AssemblyError.verification }
        let result = AVURLAsset(url: destination, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let actualTrack = try await result.loadTracks(withMediaType: .video).first, let reference else { throw AssemblyError.verification }
        let (size, transform, actualRange, descriptions) = try await actualTrack.load(.naturalSize, .preferredTransform, .timeRange, .formatDescriptions)
        guard size == reference.size, transform == reference.transform, let format = descriptions.first.map(VideoFormat.init),
              format == reference.format else { throw AssemblyError.verification }
        let actual = try FrameIndex.read(asset: result, track: actualTrack, range: actualRange).timestamps
        guard actual.count == expected.count, zip(actual, expected).allSatisfy({ pair in
            abs(CMTimeSubtract(pair.0, pair.1).seconds) <= max(1 / 600_000.0, 1 / Double(pair.0.timescale))
        }) else { throw AssemblyError.verification }
        let audioTracks = try await result.loadTracks(withMediaType: .audio)
        guard audioTracks.isEmpty == (audioRange == nil) else { throw AssemblyError.verification }
        if let expectedAudio = audioRange, let audio = audioTracks.first {
            let actual = try await audio.load(.timeRange)
            // Encoders may round the end of a packet or include a short priming interval.
            guard abs(CMTimeSubtract(actual.start, expectedAudio.start).seconds) <= 0.075,
                  abs(CMTimeSubtract(actual.end, expectedAudio.end).seconds) <= 0.075 else { throw AssemblyError.verification }
        }
    }
}
