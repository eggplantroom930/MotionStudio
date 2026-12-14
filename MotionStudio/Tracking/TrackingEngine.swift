import AVFoundation

enum TrackingEngine {
    static let minimumConfidence: Float = 0.35

    static func track(
        clip: VideoClip, startFrame: Int, displayRegion: CGRect, displayOutline: [CGPoint]? = nil,
        mode: TrackingMode = .vision, through lastFrame: Int? = nil,
        progress: @MainActor (TrackingProgress) -> Void
    ) async throws -> TrackingResult {
        let timestamps = clip.frames.timestamps
        let endFrame = lastFrame ?? timestamps.count - 1
        guard timestamps.indices.contains(startFrame), timestamps.indices.contains(endFrame), startFrame <= endFrame else {
            throw MediaError.frameUnavailable
        }

        let region = clip.geometry.visionRect(fromDisplayRect: displayRegion)
        guard !region.isEmpty else { throw MediaError.unsupportedGeometry }
        let decoder = try VideoDecoder(asset: clip.asset, track: clip.track, start: timestamps[startFrame])
        let selectedMode = displayOutline != nil && mode == .vision ? TrackingMode.opticalFlowAccurate : mode
        let outline = displayOutline?.map(clip.geometry.encodedPoint(fromDisplay:))
        let seedOutline = outline?.map {
            PixelPoint(x: $0.x * clip.geometry.encodedSize.width, y: $0.y * clip.geometry.encodedSize.height)
        }
        let proxy = try AnalysisProxy(sourceSize: clip.geometry.encodedSize, longestEdge: selectedMode.analysisEdge)
        let backend = try selectedMode.makeBackend(region: region, geometry: clip.geometry, encodedOutline: outline)
        let total = endFrame - startFrame + 1
        var samples: [TrackSample] = []

        while samples.count < total {
            try Task.checkCancellation()
            let index = startFrame + samples.count
            let timestamp = timestamps[index]
            let sample: TrackSample? = try autoreleasepool { () throws -> TrackSample? in
                guard let frame = try decoder.next() else { throw MediaError.frameUnavailable }
                guard frame.pts.isNumeric else { throw MediaError.invalidFrameTiming }
                if index == startFrame && CMTimeCompare(frame.pts, timestamp) < 0 { return nil }
                guard CMTimeCompare(frame.pts, timestamp) == 0 else { throw MediaError.frameUnavailable }

                let analysisFrame = try proxy.makeFrame(from: frame.pixels)
                let observation = try backend.observe(analysisFrame, seed: index == startFrame)
                if index == startFrame {
                    return TrackSample(
                        frameIndex: index, presentationTime: MediaTimestamp(timestamp), state: .seed,
                        bounds: PixelRect(clip.geometry.sourcePixels(fromVisionRect: region)), confidence: nil, outline: seedOutline
                    )
                }

                if let bounds = observation.bounds {
                    return TrackSample(
                        frameIndex: index, presentationTime: MediaTimestamp(timestamp), state: .tracked,
                        bounds: PixelRect(clip.geometry.sourcePixels(fromVisionRect: bounds)),
                        confidence: observation.confidence, motion: observation.motion, outline: observation.outline
                    )
                }

                return TrackSample(
                    frameIndex: index, presentationTime: MediaTimestamp(timestamp), state: .lost,
                    bounds: nil, confidence: observation.confidence
                )
            }

            guard let sample else { continue }
            samples.append(sample)
            if samples.count == 1 || samples.count.isMultiple(of: 8)
                || samples.count == total || sample.state == .lost {
                await progress(TrackingProgress(processed: samples.count, total: total))
            }
            if sample.state == .lost {
                return TrackingResult(source: clip.metadata, termination: .targetLost, samples: samples)
            }
        }

        return TrackingResult(source: clip.metadata, termination: .endOfClip, samples: samples)
    }
}
