import AVFoundation

enum TrackingEngine {
    static let minimumConfidence: Float = 0.35

    static func track(
        clip: VideoClip, startFrame: Int, displayRegion: CGRect, displayOutline: [CGPoint]? = nil,
        mode: TrackingMode = .vision, through lastFrame: Int? = nil, autoRecover: Bool = false,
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
        var backend = try selectedMode.makeBackend(region: region, geometry: clip.geometry, encodedOutline: outline)
        // Vision and the fast LK backend cannot independently verify identity after losing it.
        // A second bounded tracker keeps a geometric reference only when requested.
        let secondary: (any FrameTracking)?
        if autoRecover, (selectedMode == .vision || selectedMode == .opticalFlowFast),
           TrackingMode.available.contains(.opticalFlowSpatial) {
            secondary = try TrackingMode.opticalFlowSpatial.makeBackend(region: region, geometry: clip.geometry, encodedOutline: outline)
        } else { secondary = nil }
        var lastAgreement = timestamps[startFrame]
        var lastObserved = timestamps[startFrame]
        var lossStart: Int?
        var useSecondary = false
        let canRecover = autoRecover && (secondary != nil || selectedMode == .opticalFlowAccurate ||
                                        selectedMode == .opticalFlowPlanar || selectedMode == .opticalFlowSpatial || selectedMode == .opticalFlowXFeat)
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
                let separate = try (useSecondary ? nil : secondary?.observe(analysisFrame, seed: index == startFrame))
                let tryingRecovery = lossStart != nil
                var observation = try (tryingRecovery && secondary != nil && !useSecondary
                    ? FrameObservation(bounds: nil, confidence: nil)
                    : backend.observe(analysisFrame, seed: index == startFrame))
                if let auxiliary = separate, let secondary {
                    if let main = observation.bounds, let other = auxiliary.bounds, agree(main, other) {
                        lastAgreement = timestamp
                    } else if index > startFrame, observation.bounds == nil, auxiliary.bounds != nil,
                              let confidence = auxiliary.confidence,
                              confidence >= 0.60 || (confidence >= 0.55 && (auxiliary.motion?.inlierCount ?? 0) >= 12),
                              CMTimeSubtract(lastObserved, lastAgreement).seconds <= 0.70 {
                        // Start the next frame from the same verified track, rather than
                        // planting a new seed at the last known screen location.
                        observation = auxiliary
                        backend = secondary
                        useSecondary = true
                    }
                }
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
            let transition = samples.count >= 2 && (samples[samples.count - 2].state == .lost) != (sample.state == .lost)
            if samples.count == 1 || samples.count.isMultiple(of: 8) || samples.count == total || transition {
                await progress(TrackingProgress(processed: samples.count, total: total))
            }
            if sample.state == .lost {
                if lossStart == nil { lossStart = index }
                guard canRecover, let lossStart, index - lossStart < 179,
                      CMTimeSubtract(timestamp, timestamps[lossStart]).seconds < 3 else { break }
            } else {
                lossStart = nil
                lastObserved = timestamp
            }
        }

        return TrackingResult(source: clip.metadata,
                              termination: samples.last?.state == .lost ? .targetLost : .endOfClip, samples: samples)
    }

    private static func agree(_ first: CGRect, _ second: CGRect) -> Bool {
        let intersection = first.intersection(second)
        guard !intersection.isEmpty else { return false }
        let area = intersection.width * intersection.height
        return area >= 0.40 * (first.width * first.height + second.width * second.height - area)
    }
}
