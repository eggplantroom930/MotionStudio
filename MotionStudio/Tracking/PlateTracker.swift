import AVFoundation
import CoreImage
import Vision

struct PlateTrackResult: Codable, Equatable {
    let regions: [[CGRect]]

    var hasDetections: Bool { regions.contains { !$0.isEmpty } }

    func masks(at index: Int) -> [CGRect] {
        regions.indices.contains(index) ? regions[index] : []
    }

    func adding(_ result: TrackingResult, geometry: VideoGeometry) -> Self {
        var merged = regions
        for sample in result.samples {
            guard merged.indices.contains(sample.frameIndex), let bounds = sample.bounds else { continue }
            merged[sample.frameIndex].append(geometry.displayRect(fromSourcePixels: bounds.rect))
        }
        return Self(regions: merged)
    }
}

enum PlateTracker {
    private final class Track {
        let handler = VNSequenceRequestHandler()
        let request: VNTrackObjectRequest
        var bounds: CGRect
        var lastSeen: Double
        let detectedAt: Double

        init(bounds: CGRect, time: Double) {
            self.bounds = bounds
            lastSeen = time
            detectedAt = time
            request = VNTrackObjectRequest(detectedObjectObservation: VNDetectedObjectObservation(boundingBox: bounds))
            request.trackingLevel = .accurate
        }

        func follow(_ image: CIImage, time: Double) throws {
            try handler.perform([request], on: image)
            if let current = request.results?.first as? VNDetectedObjectObservation,
               current.confidence >= TrackingEngine.minimumConfidence,
               ViewportTransform.bounds.contains(current.boundingBox),
               !current.boundingBox.isEmpty {
                bounds = current.boundingBox
                lastSeen = time
                request.inputObservation = current
            }
        }
    }

    static func scan(clip: VideoClip, progress: @MainActor (TrackingProgress) -> Void) async throws -> PlateTrackResult {
        let times = clip.frames.timestamps
        let decoder = try VideoDecoder(asset: clip.asset, track: clip.track, start: times[0])
        let proxy = try AnalysisProxy(sourceSize: clip.geometry.encodedSize, longestEdge: 1600)
        var tracks: [Track] = []
        var frames: [[CGRect]] = []
        var nextScan = -Double.infinity

        for (index, timestamp) in times.enumerated() {
            try Task.checkCancellation()
            let regions = try autoreleasepool {
                var decoded = try decoder.next()
                while index == 0, let frame = decoded, CMTimeCompare(frame.pts, timestamp) < 0 {
                    decoded = try decoder.next()
                }
                guard let frame = decoded, CMTimeCompare(frame.pts, timestamp) == 0 else {
                    throw MediaError.frameUnavailable
                }
                let time = timestamp.seconds
                let pixels = try proxy.makeFrame(from: frame.pixels)
                let image = CIImage(cvPixelBuffer: pixels).oriented(clip.geometry.exifOrientation)
                for track in tracks { try track.follow(image, time: time) }
                tracks.removeAll { time - $0.lastSeen > 0.24 || time - $0.detectedAt > 1.2 }

                if time >= nextScan {
                    nextScan = time + 0.28
                    let detections = try PlateDetector.detect(in: image)
                    for region in detections {
                        let bounds = CGRect(x: region.minX, y: 1 - region.maxY, width: region.width, height: region.height)
                        tracks.removeAll { $0.bounds.intersects(bounds) }
                        let track = Track(bounds: bounds, time: time)
                        try track.follow(image, time: time)
                        tracks.append(track)
                    }
                }
                return tracks.map {
                    CGRect(x: $0.bounds.minX, y: 1 - $0.bounds.maxY, width: $0.bounds.width, height: $0.bounds.height)
                }
            }
            frames.append(regions)
            if index.isMultiple(of: 6) || index + 1 == times.count {
                await progress(TrackingProgress(processed: index + 1, total: times.count))
            }
        }
        return PlateTrackResult(regions: frames)
    }
}
