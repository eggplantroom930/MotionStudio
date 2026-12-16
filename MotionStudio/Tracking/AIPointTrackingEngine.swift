#if MOTIONSTUDIO_AI
import AVFoundation
import CoreVideo

/// Uses bounded, overlapping windows. The frames and queries below match the
/// shape and pixel convention validated by scripts/ai/export-trackers.py.
enum AIPointTrackingEngine {
    private static let edge = 256
    private static let window = 16
    private static let points = 9
    private static let planeSize = edge * edge
    private static let frameValues = planeSize * 3

    private enum ModelError: LocalizedError {
        case unavailable(CinematicTracker), predictionFailed(CinematicTracker), timedOut(CinematicTracker)
        var errorDescription: String? {
            switch self {
            case let .unavailable(engine): "\(engine.title) 모델을 불러올 수 없습니다."
            case let .predictionFailed(engine): "\(engine.title) 추론 중 오류가 발생했습니다."
            case let .timedOut(engine): "\(engine.title) 분석 구간이 90초 안에 끝나지 않았습니다."
            }
        }
    }

    private final class Session: @unchecked Sendable {
        let handle: OpaquePointer
        let engine: CinematicTracker

        init(_ engine: CinematicTracker) throws {
            guard let path = engine.modelURL?.path, let handle = path.withCString({ ms_ai_open($0) }) else {
                throw ModelError.unavailable(engine)
            }
            self.handle = handle
            self.engine = engine
        }

        deinit { ms_ai_close(handle) }

        func run(video: inout [Float], anchors: [CGPoint]) throws -> ([Float], [Float]) {
            var queries = anchors.flatMap { [Float(0), Float($0.x), Float($0.y)] }
            var xy = [Float](repeating: 0, count: window * points * 2)
            var visibility = [Float](repeating: 0, count: window * points)
            let started = ContinuousClock.now
            let timer = Task.detached { [self] in
                do { try await Task.sleep(for: .seconds(90)) } catch { return }
                ms_ai_stop(handle)
            }
            defer { timer.cancel() }
            let code = ms_ai_run(handle, &video, &queries, &xy, &visibility)
            try Task.checkCancellation()
            if started.duration(to: .now) >= .seconds(90) { throw ModelError.timedOut(engine) }
            guard code == 1 else { throw ModelError.predictionFailed(engine) }
            return (xy, visibility)
        }
    }

    static func track(clip: VideoClip, frames: ClosedRange<Int>, selection: SubjectSelection, engine: CinematicTracker,
                      autoRecover: Bool = true, progress: @MainActor (TrackingProgress) -> Void) async throws -> TrackingResult {
        await progress(TrackingProgress(processed: 0, total: frames.count, detail: "\(engine.title) 가중치 여는 중"))
        try Task.checkCancellation()
        let session = try Session(engine)
        return try await withTaskCancellationHandler {
            try await run(clip: clip, frames: frames, selection: selection, session: session, autoRecover: autoRecover, progress: progress)
        } onCancel: {
            ms_ai_stop(session.handle)
        }
    }

    private static func run(clip: VideoClip, frames: ClosedRange<Int>, selection: SubjectSelection, session: Session,
                            autoRecover: Bool, progress: @MainActor (TrackingProgress) -> Void) async throws -> TrackingResult {
        let times = clip.frames.timestamps
        let square = CGSize(width: edge, height: edge)
        let proxy = try AnalysisProxy(sourceSize: clip.geometry.encodedSize, rasterSize: square)
        let decoder = try VideoDecoder(asset: clip.asset, track: clip.track, start: times[frames.lowerBound])
        func toModel(_ point: CGPoint) -> CGPoint {
            let unit = clip.geometry.encodedPoint(fromDisplay: point)
            return CGPoint(x: unit.x * CGFloat(edge) - 0.5, y: unit.y * CGFloat(edge) - 0.5)
        }
        let anchors = try seedPoints(selection).map(toModel)
        let outline = selection.vertices.map(toModel)
        let r = selection.bounds
        let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                       CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)].map(toModel)
        let original = AIMotionFit(a: 1, b: 0, tx: 0, ty: 0, inliers: points, meanError: 0, confidence: 1)
        var anchorFit = original
        var buffer = [Float](repeating: 0, count: window * frameValues)
        var predictions: [AIMotionFit?] = []
        predictions.reserveCapacity(frames.count)
        var windowStart = frames.lowerBound
        var buffered = 0
        var nextRead = windowStart
        let inferenceStarted = ContinuousClock.now
        while windowStart <= frames.upperBound {
            try Task.checkCancellation()
            while buffered < window, nextRead <= frames.upperBound {
                try autoreleasepool {
                    var decoded = try decoder.next()
                    while nextRead == frames.lowerBound, let sample = decoded, sample.pts < times[nextRead] { decoded = try decoder.next() }
                    guard let decoded, decoded.pts == times[nextRead] else { throw MediaError.frameUnavailable }
                    try read(try proxy.makeFrame(from: decoded.pixels), into: &buffer, slot: buffered)
                }
                buffered += 1
                nextRead += 1
            }
            guard buffered > 0 else { break }
            if buffered < window {
                for slot in buffered..<window { copySlot(in: &buffer, from: buffered - 1, to: slot, count: 1) }
            }
            let elapsed = inferenceStarted.duration(to: .now).components.seconds
            let detail = predictions.isEmpty ? "첫 16프레임 구간 분석 중" : "\(buffered)프레임 구간 분석 중 · 경과 \(elapsed)초"
            await progress(TrackingProgress(processed: predictions.count, total: frames.count, detail: detail))
            let (coordinates, scores) = try session.run(video: &buffer, anchors: anchors.map(anchorFit.apply))
            var fits: [AIMotionFit?] = [anchorFit]
            for slot in 1..<buffered {
                let matches = anchors.indices.compactMap { point -> AIMotionFit.Match? in
                    let index = slot * points + point
                    let confidence = scores[index]
                    let x = CGFloat(coordinates[index * 2]), y = CGFloat(coordinates[index * 2 + 1])
                    guard confidence.isFinite, confidence >= 0.42, (0..<CGFloat(edge)).contains(x), (0..<CGFloat(edge)).contains(y) else { return nil }
                    return .init(origin: anchors[point], observed: CGPoint(x: x, y: y), confidence: confidence)
                }
                fits.append(AIMotionFit.fit(matches))
            }
            if !autoRecover, let loss = fits.firstIndex(where: { $0 == nil }) {
                predictions.append(contentsOf: fits.prefix(through: loss))
                break
            }
            let continuation = nextRead <= frames.upperBound
                ? ((7...12).reversed().first { fits[$0] != nil } ?? (13...15).first { fits[$0] != nil }) : nil
            if let continuation, let nextAnchor = fits[continuation] {
                predictions.append(contentsOf: fits.prefix(continuation))
                anchorFit = nextAnchor
                buffered -= continuation
                copySlot(in: &buffer, from: continuation, to: 0, count: buffered)
                windowStart += continuation
            } else {
                predictions.append(contentsOf: fits)
                if nextRead <= frames.upperBound { predictions.append(nil) }
                windowStart = frames.upperBound + 1
            }
            await progress(TrackingProgress(processed: predictions.count, total: frames.count))
        }
        let samples = makeSamples(predictions, clip: clip, start: frames.lowerBound, outline: outline, corners: corners)
        return TrackingResult(source: clip.metadata, termination: samples.last?.state == .lost ? .targetLost : .endOfClip, samples: samples)
    }

    private static func seedPoints(_ selection: SubjectSelection) throws -> [CGPoint] {
        let bounds = selection.bounds
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: bounds.minX + bounds.width * x, y: bounds.minY + bounds.height * y)
        }
        let candidates = (1...15).flatMap { row in
            (1...15).map { column in point(CGFloat(column) / 16, CGFloat(row) / 16) }
        }.filter(selection.contains)
        let grid: [CGFloat] = [0.22, 0.5, 0.78]
        return try grid.flatMap { y in
            try grid.map { x in
                let target = point(x, y)
                if selection.contains(target) { return target }
                guard let nearest = candidates.min(by: {
                    hypot($0.x - target.x, $0.y - target.y) < hypot($1.x - target.x, $1.y - target.y)
                }) else { throw TrackingBackendError.processingFailed }
                return nearest
            }
        }
    }

    private static func read(_ frame: CVPixelBuffer, into buffer: inout [Float], slot: Int) throws {
        guard CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess else { throw MediaError.readerFailed }
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let data = CVPixelBufferGetBaseAddress(frame)?.assumingMemoryBound(to: UInt8.self) else { throw MediaError.readerFailed }
        let stride = CVPixelBufferGetBytesPerRow(frame)
        buffer.withUnsafeMutableBufferPointer { storage in
            let target = storage.baseAddress! + slot * frameValues
            for y in 0..<edge {
                let row = data + y * stride
                for x in 0..<edge {
                    let pixel = y * edge + x
                    target[pixel] = Float(row[x * 4 + 2])
                    target[pixel + planeSize] = Float(row[x * 4 + 1])
                    target[pixel + 2 * planeSize] = Float(row[x * 4])
                }
            }
        }
    }

    private static func copySlot(in buffer: inout [Float], from source: Int, to target: Int, count: Int) {
        buffer.withUnsafeMutableBufferPointer { storage in
            guard let base = storage.baseAddress else { return }
            memmove(base + target * frameValues, base + source * frameValues, count * frameValues * MemoryLayout<Float>.stride)
        }
    }

    private static func makeSamples(_ fits: [AIMotionFit?], clip: VideoClip, start: Int, outline: [CGPoint], corners: [CGPoint]) -> [TrackSample] {
        let raster = clip.geometry.encodedSize
        func pixel(_ point: CGPoint) -> PixelPoint {
            PixelPoint(x: (point.x + 0.5) * raster.width / CGFloat(edge), y: (point.y + 0.5) * raster.height / CGFloat(edge))
        }
        var samples: [TrackSample] = []
        for (offset, fitted) in fits.enumerated() {
            let index = start + offset
            let time = MediaTimestamp(clip.frames.timestamps[index])
            let geometry = fitted.map { fit in outline.map { pixel(fit.apply($0)) } }
            guard let fit = fitted, let vertices = geometry, let minX = vertices.map(\.x).min(),
                  let minY = vertices.map(\.y).min(), let maxX = vertices.map(\.x).max(), let maxY = vertices.map(\.y).max() else {
                samples.append(TrackSample(frameIndex: index, presentationTime: time, state: .lost, bounds: nil, confidence: 0))
                continue
            }
            let bounds = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            let motion = TrackingMotion(corners: corners.map { pixel(fit.apply($0)) },
                                        reprojectionErrorPixels: fit.meanError * max(raster.width, raster.height) / CGFloat(edge),
                                        inlierCount: fit.inliers, candidateCount: points,
                                        rotationDegrees: atan2(fit.b, fit.a) * 180 / .pi, scale: fit.scale,
                                        reacquired: offset > 0 && fits[offset - 1] == nil)
            samples.append(TrackSample(frameIndex: index, presentationTime: time, state: offset == 0 ? .seed : .tracked,
                                       bounds: PixelRect(bounds), confidence: offset == 0 ? nil : fit.confidence,
                                       motion: motion, outline: vertices))
        }
        return samples
    }
}
#endif
