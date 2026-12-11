import AVFoundation
import Vision

enum TrackingEngine {
    static let minimumConfidence: Float = 0.35

    static func track(
        clip: VideoClip, startFrame: Int, displayRegion: CGRect,
        progress: @MainActor (TrackingProgress) -> Void
    ) async throws -> TrackingResult {
        let timestamps = clip.frames.timestamps
        guard timestamps.indices.contains(startFrame) else { throw MediaError.frameUnavailable }

        let region = clip.geometry.visionRect(fromDisplayRect: displayRegion)
        guard !region.isEmpty else { throw MediaError.unsupportedGeometry }
        let decoder = try VideoDecoder(asset: clip.asset, track: clip.track, start: timestamps[startFrame])
        let proxy = try AnalysisProxy(sourceSize: clip.geometry.encodedSize)
        let handler = VNSequenceRequestHandler()
        let total = timestamps.count - startFrame
        let seed = VNDetectedObjectObservation(boundingBox: region)
        let request = VNTrackObjectRequest(detectedObjectObservation: seed)
        request.trackingLevel = .accurate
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
                try handler.perform([request], on: analysisFrame)
                let current = request.results?.first as? VNDetectedObjectObservation
                if index == startFrame {
                    if let current { request.inputObservation = current }
                    return TrackSample(
                        frameIndex: index, presentationTime: MediaTimestamp(timestamp), state: .seed,
                        bounds: PixelRect(clip.geometry.sourcePixels(fromVisionRect: region)), confidence: nil
                    )
                }

                let confidence = current?.confidence
                let unitRect = CGRect(x: 0, y: 0, width: 1, height: 1)
                if let current, current.confidence >= minimumConfidence,
                   !current.boundingBox.isEmpty, unitRect.contains(current.boundingBox) {
                    request.inputObservation = current
                    return TrackSample(
                        frameIndex: index, presentationTime: MediaTimestamp(timestamp), state: .tracked,
                        bounds: PixelRect(clip.geometry.sourcePixels(fromVisionRect: current.boundingBox)),
                        confidence: confidence
                    )
                }

                return TrackSample(
                    frameIndex: index, presentationTime: MediaTimestamp(timestamp), state: .lost,
                    bounds: nil, confidence: confidence?.isFinite == true ? confidence : nil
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
