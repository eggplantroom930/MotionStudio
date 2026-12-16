#if MOTIONSTUDIO_AI
import AVFoundation
import CoreVideo

/// Uses bounded, overlapping windows. The frames and queries below match the
/// shape and pixel convention validated by scripts/ai/export-trackers.py.
enum AIPointTrackingEngine {
    private static let edge = 256
    private static let points = 9
    private static let planeSize = edge * edge
    private static let frameValues = planeSize * 3

    private enum ModelError: LocalizedError {
        case unavailable(CinematicTracker), predictionFailed(CinematicTracker), timedOut(CinematicTracker, Int)
        var errorDescription: String? {
            switch self {
            case let .unavailable(engine): "\(engine.title) 모델을 불러올 수 없습니다."
            case let .predictionFailed(engine): "\(engine.title) 추론 중 오류가 발생했습니다."
            case let .timedOut(engine, seconds): "\(engine.title) 분석 구간이 \(seconds)초 안에 끝나지 않았습니다."
            }
        }
    }

    private static func infer(engine: CinematicTracker, timeLimit: Int?, stop: @escaping @Sendable () -> Void,
                              run: () -> Int32) throws {
        let started = ContinuousClock.now
        let timer = timeLimit.map { seconds in
            Task.detached {
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                stop()
            }
        }
        defer { timer?.cancel() }
        let code = run()
        try Task.checkCancellation()
        if let timeLimit, started.duration(to: .now) >= .seconds(timeLimit) {
            throw ModelError.timedOut(engine, timeLimit)
        }
        guard code == 1 else { throw ModelError.predictionFailed(engine) }
    }

    private final class FlowSession: @unchecked Sendable {
        let handle: OpaquePointer
        let engine: CinematicTracker

        init(_ engine: CinematicTracker) throws {
            guard let path = engine.modelURL?.path, let handle = path.withCString({ ms_flow_open($0) }) else {
                throw ModelError.unavailable(engine)
            }
            self.engine = engine
            self.handle = handle
        }

        deinit { ms_flow_close(handle) }

        func vectors(from first: inout [Float], to second: inout [Float], into vectors: inout [Float],
                     timeLimit: Int?) throws {
            try infer(engine: engine, timeLimit: timeLimit, stop: { [self] in ms_flow_stop(handle) }) {
                ms_flow_run(handle, &first, &second, &vectors)
            }
        }
    }

    private final class Session: @unchecked Sendable {
        let handle: OpaquePointer
        let engine: CinematicTracker
        var window: Int { engine.framesPerWindow }

        init(_ engine: CinematicTracker) throws {
            guard let path = engine.modelURL?.path,
                  let handle = path.withCString({ ms_ai_open($0, Int32(engine.framesPerWindow)) }) else {
                throw ModelError.unavailable(engine)
            }
            self.handle = handle
            self.engine = engine
        }

        deinit { ms_ai_close(handle) }

        func run(video: inout [Float], anchors: [CGPoint], timeLimit: Int?) throws -> ([Float], [Float]) {
            var queries = anchors.flatMap { [Float(0), Float($0.x), Float($0.y)] }
            var xy = [Float](repeating: 0, count: window * points * 2)
            var visibility = [Float](repeating: 0, count: window * points)
            try infer(engine: engine, timeLimit: timeLimit, stop: { [self] in ms_ai_stop(handle) }) {
                ms_ai_run(handle, &video, &queries, &xy, &visibility)
            }
            return (xy, visibility)
        }
    }

    static func track(clip: VideoClip, frames: ClosedRange<Int>, selection: SubjectSelection, engine: CinematicTracker,
                      autoRecover: Bool = true, timeLimit: Int? = 90,
                      progress: @MainActor (TrackingProgress) -> Void) async throws -> TrackingResult {
        await progress(TrackingProgress(processed: 0, total: frames.count, detail: "\(engine.title) 가중치 여는 중"))
        try Task.checkCancellation()
        if CinematicTracker.flowModels.contains(engine) {
            let session = try FlowSession(engine)
            return try await withTaskCancellationHandler {
                try await runFlow(clip: clip, frames: frames, selection: selection, session: session,
                                  timeLimit: timeLimit, progress: progress)
            } onCancel: { ms_flow_stop(session.handle) }
        }
        let session = try Session(engine)
        return try await withTaskCancellationHandler {
            try await run(clip: clip, frames: frames, selection: selection, session: session, autoRecover: autoRecover,
                          timeLimit: timeLimit, progress: progress)
        } onCancel: {
            ms_ai_stop(session.handle)
        }
    }

    private static func run(clip: VideoClip, frames: ClosedRange<Int>, selection: SubjectSelection, session: Session,
                            autoRecover: Bool, timeLimit: Int?,
                            progress: @MainActor (TrackingProgress) -> Void) async throws -> TrackingResult {
        let times = clip.frames.timestamps
        let window = session.window
        let square = CGSize(width: edge, height: edge)
        let proxy = try AnalysisProxy(sourceSize: clip.geometry.encodedSize, rasterSize: square,
                                      preservesAspect: session.engine == .coTracker3Long)
        let content = proxy.contentRect
        let samplingBounds = content.offsetBy(dx: -0.5, dy: -0.5)
        let decoder = try VideoDecoder(asset: clip.asset, track: clip.track, start: times[frames.lowerBound])
        func toModel(_ point: CGPoint) -> CGPoint {
            let unit = clip.geometry.encodedPoint(fromDisplay: point)
            return CGPoint(x: content.minX + unit.x * content.width - 0.5,
                           y: content.minY + unit.y * content.height - 0.5)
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
            let detail = predictions.isEmpty ? "첫 \(buffered)프레임 구간 분석 중" : "\(buffered)프레임 구간 분석 중 · 경과 \(elapsed)초"
            await progress(TrackingProgress(processed: predictions.count, total: frames.count, detail: detail))
            let (coordinates, scores) = try session.run(video: &buffer, anchors: anchors.map(anchorFit.apply), timeLimit: timeLimit)
            var fits: [AIMotionFit?] = [anchorFit]
            for slot in 1..<buffered {
                let matches = anchors.indices.compactMap { pointIndex -> AIMotionFit.Match? in
                    let index = slot * points + pointIndex
                    let confidence = scores[index]
                    let x = CGFloat(coordinates[index * 2]), y = CGFloat(coordinates[index * 2 + 1])
                    let point = CGPoint(x: x, y: y)
                    guard confidence.isFinite, confidence >= 0.42,
                          (0..<CGFloat(edge)).contains(x), (0..<CGFloat(edge)).contains(y),
                          session.engine != .coTracker3Long || samplingBounds.contains(point) else { return nil }
                    return .init(origin: anchors[pointIndex], observed: point, confidence: confidence)
                }
                fits.append(AIMotionFit.fit(matches))
            }
            if !autoRecover, let loss = fits.firstIndex(where: { $0 == nil }) {
                predictions.append(contentsOf: fits.prefix(through: loss))
                break
            }
            let preferred = (window / 2 - 1)...(window * 3 / 4)
            let fallback = (preferred.upperBound + 1)..<window
            let continuation = buffered == window && nextRead <= frames.upperBound
                ? (preferred.reversed().first { fits[$0] != nil } ?? fallback.first { fits[$0] != nil }) : nil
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
        let samples = makeSamples(predictions, clip: clip, start: frames.lowerBound, outline: outline, corners: corners, content: content)
        return TrackingResult(source: clip.metadata, termination: samples.last?.state == .lost ? .targetLost : .endOfClip, samples: samples)
    }

    private static func runFlow(clip: VideoClip, frames: ClosedRange<Int>, selection: SubjectSelection, session: FlowSession,
                                timeLimit: Int?, progress: @MainActor (TrackingProgress) -> Void) async throws -> TrackingResult {
        let times = clip.frames.timestamps
        let proxy = try AnalysisProxy(sourceSize: clip.geometry.encodedSize, rasterSize: CGSize(width: edge, height: edge))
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
        var fit = AIMotionFit(a: 1, b: 0, tx: 0, ty: 0, inliers: points, meanError: 0, confidence: 1)
        var predictions: [AIMotionFit?] = [fit]
        var previous = [Float](repeating: 0, count: frameValues)
        var next = previous
        var forward = [Float](repeating: 0, count: 2 * planeSize)
        var backward = forward

        for frame in frames {
            try Task.checkCancellation()
            try autoreleasepool {
                var decoded = try decoder.next()
                while frame == frames.lowerBound, let sample = decoded, sample.pts < times[frame] { decoded = try decoder.next() }
                guard let decoded, decoded.pts == times[frame] else { throw MediaError.frameUnavailable }
                try read(try proxy.makeFrame(from: decoded.pixels), into: &next, slot: 0)
            }
            if frame != frames.lowerBound {
                await progress(.init(processed: predictions.count, total: frames.count, detail: "정방향·역방향 픽셀 이동 검증"))
                try session.vectors(from: &previous, to: &next, into: &forward, timeLimit: timeLimit)
                try session.vectors(from: &next, to: &previous, into: &backward, timeLimit: timeLimit)
                let matches = anchors.compactMap { origin -> AIMotionFit.Match? in
                    let start = fit.apply(origin)
                    guard let delta = vector(in: forward, at: start) else { return nil }
                    let finish = CGPoint(x: start.x + delta.dx, y: start.y + delta.dy)
                    guard let reverse = vector(in: backward, at: finish) else { return nil }
                    let error = hypot(delta.dx + reverse.dx, delta.dy + reverse.dy)
                    guard error < 1.75 else { return nil }
                    return .init(origin: origin, observed: finish, confidence: Float(1 - error / 3.5))
                }
                guard let updated = AIMotionFit.fit(matches) else {
                    predictions.append(nil)
                    break
                }
                fit = updated
                predictions.append(fit)
            }
            swap(&previous, &next)
        }
        await progress(.init(processed: predictions.count, total: frames.count))
        let samples = makeSamples(predictions, clip: clip, start: frames.lowerBound, outline: outline, corners: corners)
        return TrackingResult(source: clip.metadata, termination: samples.last?.state == .lost ? .targetLost : .endOfClip, samples: samples)
    }

    private static func vector(in flow: [Float], at point: CGPoint) -> CGVector? {
        guard (0..<CGFloat(edge - 1)).contains(point.x), (0..<CGFloat(edge - 1)).contains(point.y) else { return nil }
        let x = Int(point.x), y = Int(point.y)
        let u = Float(point.x - CGFloat(x)), v = Float(point.y - CGFloat(y))
        func interpolate(_ plane: Int) -> CGFloat {
            let i = plane * planeSize + y * edge + x
            let top = flow[i] * (1 - u) + flow[i + 1] * u
            let bottom = flow[i + edge] * (1 - u) + flow[i + edge + 1] * u
            return CGFloat(top * (1 - v) + bottom * v)
        }
        let xFlow = interpolate(0), yFlow = interpolate(1)
        guard xFlow.isFinite, yFlow.isFinite else { return nil }
        return CGVector(dx: xFlow, dy: yFlow)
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

    private static func makeSamples(_ fits: [AIMotionFit?], clip: VideoClip, start: Int, outline: [CGPoint], corners: [CGPoint],
                                    content: CGRect = CGRect(x: 0, y: 0, width: edge, height: edge)) -> [TrackSample] {
        let raster = clip.geometry.encodedSize
        func pixel(_ point: CGPoint) -> PixelPoint {
            PixelPoint(x: (point.x + 0.5 - content.minX) * raster.width / content.width,
                       y: (point.y + 0.5 - content.minY) * raster.height / content.height)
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
                                        reprojectionErrorPixels: fit.meanError * max(raster.width / content.width, raster.height / content.height),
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
