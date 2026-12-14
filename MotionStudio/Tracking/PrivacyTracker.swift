import AVFoundation
import CoreImage
import CoreVideo

enum PrivacyDirection: String, Codable, CaseIterable, Identifiable {
    case forward = "정방향", backward = "역방향", both = "양방향"
    var id: Self { self }
}

enum PrivacyTracker {
    private final class Track {
        var mask: PrivacyMask
        var lastShape: PrivacyShape
        var handle: (any FrameTracking)?
        var lastEvidence: Double
        var lastDetection: Double
        var sample: PrivacySample

        init(kind: PrivacyKind, shape: PrivacyShape, confidence: Float?, frame: Int, time: Double,
             mode: TrackingMode, name: String, state: PrivacySample.State = .detected) {
            self.mask = PrivacyMask(name: name, kind: kind, trackingMode: mode, samples: [])
            if kind == .face { mask.effect.padding = 14 }
            lastShape = shape
            lastEvidence = time
            lastDetection = time
            sample = PrivacySample(frame: frame, shape: shape, confidence: confidence, state: state)
        }

        func seed(geometry: VideoGeometry, pixels: CVPixelBuffer) throws {
            let region = geometry.visionRect(fromDisplayRect: lastShape.bounds)
            guard !region.isEmpty else { handle = nil; return }
            let points = lastShape.vertices.map(geometry.encodedPoint(fromDisplay:))
            let edgeTurns = points.indices.map { index -> CGFloat in
                let a = points[index], b = points[(index + 1) % points.count], c = points[(index + 2) % points.count]
                return (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
            }
            let convex = edgeTurns.allSatisfy { $0 > 0.0000001 } || edgeTurns.allSatisfy { $0 < -0.0000001 }
            let inside = points.allSatisfy { $0.x >= 0 && $0.y >= 0 && $0.x <= 1 && $0.y <= 1 }
            let outline = mask.trackingMode != .vision && points.count <= 32 && convex && inside ? points : nil
            handle = try mask.trackingMode.makeBackend(region: region, geometry: geometry, encodedOutline: outline)
            _ = try handle?.observe(pixels, seed: true)
        }

        func follow(_ pixels: CVPixelBuffer, geometry: VideoGeometry, index: Int,
                    time: Double, settings: PrivacyAnalysis) throws {
            let observation = try handle?.observe(pixels, seed: false)
            let measured = observation?.confidence
            if let observation, let observed = observation.bounds,
               let confidence = measured, confidence >= settings.minimumTrackingConfidence {
                let bounds = geometry.displayRect(fromSourcePixels: geometry.sourcePixels(fromVisionRect: observed))
                if !bounds.intersection(PrivacyAnalysis.unit).isEmpty {
                    let candidate: PrivacyShape
                    if let outline = observation.outline, outline.count == lastShape.vertices.count {
                        var transformed = lastShape
                        transformed.vertices = outline.map(geometry.displayPoint(fromSourcePixels:))
                        candidate = transformed
                    } else {
                        candidate = lastShape.fitted(to: bounds)
                    }
                    // Keep the detector/tracker's current center. Dampen changes
                    // in width and height while covering the measured silhouette.
                    let old = lastShape.bounds
                    let next = candidate.bounds
                    let smoothing = min(1, max(0, settings.stability))
                    let width = max(next.width, next.width + (old.width - next.width) * smoothing * 0.55)
                    let height = max(next.height, next.height + (old.height - next.height) * smoothing * 0.55)
                    let shape = candidate.fitted(to: CGRect(x: next.midX - width / 2, y: next.midY - height / 2, width: width, height: height))
                    if shape.isDrawable {
                        lastEvidence = time
                        lastShape = shape
                        sample = PrivacySample(frame: index, shape: shape, confidence: confidence, state: .tracked)
                        return
                    }
                }
            }
            let elapsed = abs(time - lastEvidence)
            let box = lastShape.bounds
            if elapsed <= 0.85 {
                let padding = min(0.60, 0.16 + elapsed * 0.35)
                let conservative = lastShape.fitted(to: box.insetBy(dx: -box.width * padding, dy: -box.height * padding))
                sample = PrivacySample(frame: index, shape: conservative, confidence: measured, state: .uncertain)
            } else {
                handle = nil
                sample = PrivacySample(frame: index, shape: nil, confidence: measured, state: .lost)
            }
        }

        func detect(_ match: PrivacyDetection, frame: Int, time: Double, geometry: VideoGeometry,
                    pixels: CVPixelBuffer) throws {
            let observed = match.bounds
            let box = lastShape.bounds
            if sample.state == .tracked, abs(time - lastDetection) < 1.5, PrivacyDetection.overlap(box, observed) > 0.60 {
                lastShape = lastShape.fitted(to: box.union(observed))
            } else {
                lastShape = lastShape.fitted(to: observed)
                try seed(geometry: geometry, pixels: pixels)
            }
            lastEvidence = time
            lastDetection = time
            sample = PrivacySample(frame: frame, shape: lastShape, confidence: match.confidence, state: .detected)
        }
    }

    private struct SceneChanges {
        private let context = CIContext(options: [.cacheIntermediates: false])
        private var previous: [UInt8]?
        private let edge = 12

        mutating func cut(_ image: CIImage) -> Bool {
            let extent = image.extent
            let region = CGRect(x: 0, y: 0, width: edge, height: edge)
            let thumbnail = image.transformed(by: CGAffineTransform(scaleX: region.width / extent.width,
                                                                  y: region.height / extent.height))
            var pixels = [UInt8](repeating: 0, count: edge * edge * 4)
            pixels.withUnsafeMutableBytes {
                if let base = $0.baseAddress {
                    context.render(thumbnail, toBitmap: base, rowBytes: edge * 4, bounds: region,
                                   format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
                }
            }
            defer { previous = pixels }
            guard let previous else { return false }
            var difference = 0
            var changed = 0
            for index in stride(from: 0, to: pixels.count, by: 4) {
                let distance = (0..<3).reduce(0) { $0 + abs(Int(pixels[index + $1]) - Int(previous[index + $1])) }
                difference += distance
                if distance > 210 { changed += 1 }
            }
            return difference / (edge * edge * 3) > 55 && changed * 3 > edge * edge * 2
        }
    }

    static func scan(clip: VideoClip, range: ClosedRange<Int>, model: PrivacyModel, settings: PrivacyAnalysis,
                     mode: TrackingMode, control: PrivacyAnalysisControl? = nil,
                     progress: @MainActor (TrackingProgress) -> Void) async throws -> PlateTrackResult {
        let timestamps = clip.frames.timestamps
        guard timestamps.indices.contains(range.lowerBound), timestamps.indices.contains(range.upperBound) else {
            throw MediaError.frameUnavailable
        }
        let detector = try PrivacyDetector(model: model)
        let proxy = try AnalysisProxy(sourceSize: clip.geometry.encodedSize, longestEdge: settings.proxyEdge)
        let reader = try reader(for: clip, startingAt: range.lowerBound)
        var tracks: [Track] = []
        var finished: [PrivacyMask] = []
        var scene = SceneChanges()
        var lastScan = -Double.infinity
        var serial = 0

        for index in range {
            try await control?.checkpoint()
            try Task.checkCancellation()
            try autoreleasepool {
                let frame = try next(reader, at: timestamps[index])
                let pixels = try proxy.makeFrame(from: frame)
                let time = timestamps[index].seconds
                let cut = scene.cut(CIImage(cvPixelBuffer: pixels))
                let expired = tracks.filter { cut || time - $0.lastEvidence > 2.5 }
                for track in expired {
                    track.mask.samples.append(PrivacySample(frame: index, shape: nil, confidence: nil, state: .lost))
                    finished.append(track.mask)
                }
                tracks.removeAll { cut || time - $0.lastEvidence > 2.5 }
                for track in tracks {
                    try track.follow(pixels, geometry: clip.geometry, index: index, time: time, settings: settings)
                }
                if cut || time - lastScan >= max(0.08, settings.redetectInterval) {
                    let original = CIImage(cvPixelBuffer: frame).oriented(clip.geometry.exifOrientation)
                    let candidates = try detector.detect(in: original, settings: settings)
                    let unmatched = try associate(candidates, with: tracks, frame: index, time: time,
                                                  geometry: clip.geometry, pixels: pixels)
                    for detection in unmatched where tracks.count < settings.maximumObjects {
                        serial += 1
                        let box = detection.bounds
                        let padded = box.insetBy(dx: -box.width * 0.09, dy: -box.height * (model.kind == .face ? 0.20 : 0.18))
                        let shape = PrivacyShape(padded, form: model.kind == .face ? .ellipse : .quad)
                        let track = Track(kind: model.kind, shape: shape, confidence: detection.confidence,
                                          frame: index, time: time, mode: mode, name: "\(model.kind.title) \(serial)")
                        try track.seed(geometry: clip.geometry, pixels: pixels)
                        tracks.append(track)
                    }
                    lastScan = time
                }
                for track in tracks { track.mask.samples.append(track.sample) }
            }
            if index.isMultiple(of: 6) || index == range.upperBound {
                await progress(TrackingProgress(processed: index - range.lowerBound + 1, total: range.count))
            }
        }
        return PlateTrackResult(objects: (finished + tracks.map(\.mask)).filter { !$0.samples.isEmpty },
                                coverage: [PrivacyCoverage(kind: model.kind, frames: range, roi: settings.roi)])
    }

    private static func associate(_ candidates: [PrivacyDetection], with tracks: [Track], frame: Int,
                                  time: Double, geometry: VideoGeometry, pixels: CVPixelBuffer) throws -> [PrivacyDetection] {
        var pairs: [(track: Int, detection: Int, score: CGFloat)] = []
        for (trackIndex, track) in tracks.enumerated() {
            let previous = track.lastShape.bounds
            for (index, item) in candidates.enumerated() {
                let overlap = PrivacyDetection.overlap(previous, item.bounds)
                let distance = hypot(previous.midX - item.bounds.midX, previous.midY - item.bounds.midY)
                let scale = max(previous.width, previous.height)
                guard overlap >= 0.12 || (track.sample.state != .lost && distance < scale * 0.48) else { continue }
                pairs.append((trackIndex, index, overlap - distance * 0.3))
            }
        }
        var assignedTracks = Set<Int>()
        var assignedDetections = Set<Int>()
        for pair in pairs.sorted(by: { $0.score > $1.score }) {
            guard !assignedTracks.contains(pair.track), !assignedDetections.contains(pair.detection) else { continue }
            let candidate = candidates[pair.detection]
            let bounds = candidate.bounds
            let padded = bounds.insetBy(dx: -bounds.width * 0.09, dy: -bounds.height * 0.18)
            try tracks[pair.track].detect(PrivacyDetection(bounds: padded, confidence: candidate.confidence),
                                         frame: frame, time: time, geometry: geometry, pixels: pixels)
            assignedTracks.insert(pair.track)
            assignedDetections.insert(pair.detection)
        }
        return candidates.enumerated().compactMap { assignedDetections.contains($0.offset) ? nil : $0.element }
    }

    static func retrack(_ object: PrivacyMask, seed: PrivacySample, in clip: VideoClip, range: ClosedRange<Int>,
                        direction: PrivacyDirection, settings: PrivacyAnalysis, control: PrivacyAnalysisControl? = nil,
                        progress: @MainActor (TrackingProgress) -> Void) async throws -> PrivacyMask {
        guard let shape = seed.shape, range.contains(seed.frame) else { throw MediaError.frameUnavailable }
        let timestamps = clip.frames.timestamps
        let proxy = try AnalysisProxy(sourceSize: clip.geometry.encodedSize, longestEdge: settings.proxyEdge)
        var replacement: [PrivacySample] = []
        let anchors = Dictionary(uniqueKeysWithValues: object.samples.filter { $0.state == .manual }.map { ($0.frame, $0) })
        let count = (direction == .forward ? 0 : seed.frame - range.lowerBound) +
            (direction == .backward ? 0 : range.upperBound - seed.frame)
        var processed = 0

        // Each direction starts from the same independently decoded anchor.
        for backward in [false, true] {
            if backward && direction == .forward || !backward && direction == .backward { continue }
            let seedReader = try reader(for: clip, startingAt: seed.frame)
            let tracker = Track(kind: object.kind, shape: shape, confidence: nil, frame: seed.frame,
                                time: timestamps[seed.frame].seconds, mode: object.trackingMode, name: object.name,
                                state: .manual)
            var scene = SceneChanges()
            try autoreleasepool {
                let pixels = try proxy.makeFrame(from: next(seedReader, at: timestamps[seed.frame]))
                try tracker.seed(geometry: clip.geometry, pixels: pixels)
                _ = scene.cut(CIImage(cvPixelBuffer: pixels))
            }
            var blocked = false

            func process(_ index: Int, pixels: CVPixelBuffer) throws {
                blocked = scene.cut(CIImage(cvPixelBuffer: pixels)) || blocked
                if let anchor = anchors[index], let shape = anchor.shape {
                    tracker.lastShape = shape
                    tracker.lastEvidence = timestamps[index].seconds
                    try tracker.seed(geometry: clip.geometry, pixels: pixels)
                    blocked = false
                    replacement.append(anchor)
                } else if blocked {
                    replacement.append(PrivacySample(frame: index, shape: nil, confidence: nil, state: .lost))
                } else {
                    try tracker.follow(pixels, geometry: clip.geometry, index: index, time: timestamps[index].seconds, settings: settings)
                    replacement.append(tracker.sample)
                }
            }
            if backward {
                var upper = seed.frame - 1
                while upper >= range.lowerBound {
                    try await control?.checkpoint()
                    try Task.checkCancellation()
                    let lower = max(upper - 1, range.lowerBound)
                    let reader = try reader(for: clip, startingAt: lower)
                    // Only two reduced-resolution frames are held in reverse order.
                    let batch = try (lower...upper).map { index in
                        try autoreleasepool { (index, try proxy.makeFrame(from: next(reader, at: timestamps[index]))) }
                    }
                    for (index, frame) in batch.reversed() {
                        try process(index, pixels: frame)
                        processed += 1
                    }
                    await progress(TrackingProgress(processed: processed, total: max(1, count)))
                    upper = lower - 1
                }
            } else if seed.frame < range.upperBound {
                let reader = try reader(for: clip, startingAt: seed.frame + 1)
                for index in (seed.frame + 1)...range.upperBound {
                    try await control?.checkpoint()
                    try Task.checkCancellation()
                    try autoreleasepool {
                        let frame = try proxy.makeFrame(from: next(reader, at: timestamps[index]))
                        try process(index, pixels: frame)
                    }
                    processed += 1
                    if processed.isMultiple(of: 6) || processed == count {
                        await progress(TrackingProgress(processed: processed, total: max(1, count)))
                    }
                }
            }
        }

        var result = object
        var samples = Dictionary(uniqueKeysWithValues: object.samples.map { ($0.frame, $0) })
        for sample in replacement where samples[sample.frame]?.state != .manual { samples[sample.frame] = sample }
        samples[seed.frame] = seed
        result.samples = samples.values.sorted { $0.frame < $1.frame }
        return result
    }

    static func analyzeFrame(clip: VideoClip, index: Int, model: PrivacyModel, settings: PrivacyAnalysis) async throws -> [PrivacyDetection] {
        let detector = try PrivacyDetector(model: model)
        return try autoreleasepool {
            let reader = try reader(for: clip, startingAt: index)
            let pixels = try next(reader, at: clip.frames.timestamps[index])
            return try detector.detect(in: CIImage(cvPixelBuffer: pixels).oriented(clip.geometry.exifOrientation), settings: settings)
        }
    }

    private static func reader(for clip: VideoClip, startingAt index: Int) throws -> VideoDecoder {
        try VideoDecoder(asset: clip.asset, track: clip.track, start: clip.frames.timestamps[index])
    }

    private static func next(_ reader: VideoDecoder, at time: CMTime) throws -> CVPixelBuffer {
        while let frame = try reader.next() {
            if frame.pts == time { return frame.pixels }
            if frame.pts > time { break }
        }
        throw MediaError.frameUnavailable
    }
}
