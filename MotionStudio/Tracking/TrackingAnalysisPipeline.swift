import AVFoundation

enum AnalysisQuality: String, Codable, CaseIterable, Identifiable {
    case ultraFast, fast, balanced, high, ultra, extreme, research, custom

    var id: Self { self }

    var title: String {
        switch self {
        case .ultraFast: "Level 1 · Ultra Fast"
        case .fast: "Level 2 · Fast"
        case .balanced: "Level 3 · Balanced"
        case .high: "Level 4 · High"
        case .ultra: "Level 5 · Ultra"
        case .extreme: "Level 6 · Extreme"
        case .research: "Level 7 · Research"
        case .custom: "Custom · 직접 선택"
        }
    }

    var engines: [CinematicTracker] {
        switch self {
        case .ultraFast: [.openCVFast]
        case .fast: [.openCV]
        case .balanced: [.openCVSpatial]
        case .high: [.coTracker3]
        case .ultra: [.coTracker3, .tapirStandard]
        case .extreme: [.coTracker3, .tapir, .raftLarge]
        case .research: [.coTracker3Long, .tapir, .tapirStandard, .raftLarge, .openCVXFeat]
        case .custom: []
        }
    }
}

struct TrackingPipelinePreset: Codable, Equatable {
    var version = 1
    let quality: AnalysisQuality
    let primary: CinematicTracker
    let secondary: [CinematicTracker]
    let fusion: TrackingFusion
    let unlimited: Bool
    let reusePasses: Bool

    var isValid: Bool {
        version == 1 && Set([primary] + secondary).count == secondary.count + 1
            && secondary.allSatisfy { $0 != .highest } && (primary != .highest || secondary.isEmpty)
    }
}

enum TrackingFusion: String, Codable, CaseIterable, Identifiable {
    case confidence, median, priority
    var id: Self { self }
    var title: String {
        switch self {
        case .confidence: "신뢰도 가중 평균"
        case .median: "중앙 후보"
        case .priority: "선택 순서"
        }
    }
}

struct TrackingAnalysisPipeline {
    let engines: [CinematicTracker]
    let fusion: TrackingFusion
    let timeLimit: Int?

    private enum PipelineError: LocalizedError {
        case missing([CinematicTracker]), thermal

        var errorDescription: String? {
            switch self {
            case .missing(let engines): "AI 모델 관리에서 다음 모델을 설치하세요. " + engines.map(\.title).joined(separator: ", ")
            case .thermal: "기기 온도가 높아 분석을 중단했습니다. 기기가 식은 후 다시 실행하세요."
            }
        }
    }

    var missing: [CinematicTracker] { engines.filter { !CinematicTracker.available.contains($0) } }

    func analyze(clip: VideoClip, frames: ClosedRange<Int>, selection: SubjectSelection, autoRecover: Bool,
                 checkpoint: TrackingAnalysisCheckpoint? = nil,
                 progress: @MainActor (CinematicTracker, TrackingProgress) -> Void) async throws -> (TrackingResult, CinematicTracker, Report?) {
        let unavailable = missing
        guard unavailable.isEmpty else { throw PipelineError.missing(unavailable) }
        var results: [TrackingResult] = []
        var measurements: [Report.Measurement] = []
        var used: CinematicTracker = .highest
        for (index, engine) in engines.enumerated() {
            try Task.checkCancellation()
            if let recovered = checkpoint?.load(engine) {
                used = recovered.engine
                results.append(recovered.result)
                measurements.append(.init(engine: recovered.engine, seconds: recovered.seconds,
                                          result: recovered.result, reused: true))
                await progress(used, .init(processed: (index + 1) * frames.count, total: engines.count * frames.count,
                                           detail: "저장된 모델 분석 복원 · \(index + 1)/\(engines.count)"))
                continue
            }
            guard ProcessInfo.processInfo.thermalState != .critical else { throw PipelineError.thermal }
            let start = ContinuousClock.now
            let (result, actual) = try await CinematicTracker.analyze(clip: clip, start: frames.lowerBound, end: frames.upperBound,
                selection: selection, requested: engine, autoRecover: autoRecover, timeLimit: timeLimit) { analyzer, update in
                let detail = ["\(index + 1)/\(engines.count) 모델", update.detail].compactMap { $0 }.joined(separator: " · ")
                progress(analyzer, .init(processed: index * frames.count + update.processed,
                                         total: engines.count * frames.count, detail: detail))
            }
            used = actual
            results.append(result)
            let elapsed = start.duration(to: .now).components
            let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
            try checkpoint?.save(.init(result: result, engine: actual, seconds: seconds), for: engine)
            measurements.append(.init(engine: actual, seconds: seconds, result: result))
        }
        guard let result = results.first else { throw TrackingBackendError.unavailable }
        guard results.count > 1 else { return (result, used, nil) }
        let (combined, disputes) = try Self.combine(results, frames: frames, times: clip.frames.timestamps, method: fusion)
        let report = Report(measurements: measurements, disputedFrames: disputes, method: fusion, requestedFrames: frames.count)
        return (combined, measurements[0].engine, report)
    }

    struct Report: Codable, Equatable {
        struct Measurement: Codable, Equatable, Identifiable {
            struct Point: Codable, Equatable, Identifiable {
                let frame: Int
                let x: Double
                let y: Double
                let confidence: Float?
                var id: Int { frame }
            }

            let engine: CinematicTracker
            let seconds: Double
            let tracked: Int
            let reused: Bool?
            let points: [Point]?
            var id: CinematicTracker { engine }

            init(engine: CinematicTracker, seconds: Double, result: TrackingResult, reused: Bool = false) {
                self.engine = engine
                self.seconds = seconds
                self.reused = reused
                tracked = result.samples.reduce(0) { $0 + ($1.state == .tracked ? 1 : 0) }
                // Keep the project report small. The complete trace can still be
                // recovered from the per-model checkpoint when caching is enabled.
                let stride = max(1, (result.samples.count + 119) / 120)
                points = result.samples.enumerated().compactMap { offset, sample in
                    guard offset.isMultiple(of: stride) || offset == result.samples.count - 1,
                          let rect = sample.bounds?.rect else { return nil }
                    return Point(frame: sample.frameIndex, x: rect.midX, y: rect.midY, confidence: sample.confidence)
                }
            }
        }

        let measurements: [Measurement]
        let disputedFrames: [Int]
        let method: TrackingFusion
        let requestedFrames: Int
    }

    static func combine(_ results: [TrackingResult], frames: ClosedRange<Int>, times: [CMTime],
                        method: TrackingFusion) throws -> (TrackingResult, [Int]) {
        guard let first = results.first, let seed = first.sample(at: frames.lowerBound), seed.bounds != nil,
              times.indices.contains(frames.upperBound) else { throw TrackingBackendError.processingFailed }
        var samples = [seed]
        var disputes: [Int] = []
        for index in frames.dropFirst() {
            try Task.checkCancellation()
            let candidates = results.compactMap { result -> Candidate? in
                guard let sample = result.sample(at: index), sample.state == .tracked,
                      let rect = sample.bounds?.rect, !rect.isEmpty,
                      let score = sample.confidence, score.isFinite, score > 0 else { return nil }
                return Candidate(sample: sample, rect: rect, score: min(1, Double(score)))
            }
            // A strict majority of the available opinions must agree. Two passes
            // must agree with each other; a missing or conflicting pass stays visible as a gap.
            let support = candidates.map { candidate in candidates.filter { candidate.agrees(with: $0) } }
            let majority = max(2, candidates.count / 2 + 1)
            let best = support.enumerated().max { lhs, rhs in
                if lhs.element.count != rhs.element.count { return lhs.element.count < rhs.element.count }
                return candidates[lhs.offset].score < candidates[rhs.offset].score
            }
            guard let best, best.element.count >= majority else {
                if !candidates.isEmpty { disputes.append(index) }
                samples.append(.init(frameIndex: index, presentationTime: MediaTimestamp(times[index]), state: .lost, bounds: nil, confidence: 0))
                continue
            }
            if best.element.count != candidates.count { disputes.append(index) }
            let selected = best.element
            let chosen: Candidate
            switch method {
            case .priority: chosen = selected[0]
            case .median:
                chosen = selected.min { first, second in
                    selected.reduce(0.0) { $0 + first.distance(to: $1) } < selected.reduce(0.0) { $0 + second.distance(to: $1) }
                } ?? candidates[best.offset]
            case .confidence: chosen = candidates[best.offset]
            }
            samples.append(chosen.output(using: method == .confidence ? selected : [chosen], recovered: samples.last?.state == .lost))
        }
        let termination: TrackingResult.Termination = samples.last?.state == .lost ? .targetLost : .endOfClip
        return (.init(source: first.source, termination: termination, samples: samples), disputes)
    }

    private struct Candidate {
        let sample: TrackSample
        let rect: CGRect
        let score: Double

        func distance(to other: Self) -> CGFloat {
            hypot(rect.midX - other.rect.midX, rect.midY - other.rect.midY)
        }

        func agrees(with other: Self) -> Bool {
            let size = min(hypot(rect.width, rect.height), hypot(other.rect.width, other.rect.height))
            return distance(to: other) <= max(2, size * 0.12)
                && abs(log(rect.width / other.rect.width)) <= 0.24
                && abs(log(rect.height / other.rect.height)) <= 0.24
        }

        func output(using candidates: [Self], recovered: Bool) -> TrackSample {
            let total = candidates.reduce(0) { $0 + $1.score }
            func mean(_ value: (Self) -> Double) -> Double {
                candidates.reduce(0) { $0 + value($1) * $1.score } / total
            }
            let bounds = CGRect(x: mean { $0.rect.minX }, y: mean { $0.rect.minY },
                                width: mean { $0.rect.width }, height: mean { $0.rect.height })
            // Keep the selected model's corner layout and fit it to the agreed bounds.
            func point(_ original: PixelPoint) -> PixelPoint {
                PixelPoint(x: bounds.minX + (original.x - rect.minX) * bounds.width / rect.width,
                           y: bounds.minY + (original.y - rect.minY) * bounds.height / rect.height)
            }
            let motion = sample.motion.map {
                TrackingMotion(corners: $0.corners.map(point), reprojectionErrorPixels: $0.reprojectionErrorPixels,
                               inlierCount: $0.inlierCount, candidateCount: $0.candidateCount, rotationDegrees: $0.rotationDegrees,
                               scale: $0.scale * sqrt(bounds.width * bounds.height / (rect.width * rect.height)),
                               reacquired: recovered)
            }
            return TrackSample(frameIndex: sample.frameIndex, presentationTime: sample.presentationTime, state: .tracked,
                               bounds: PixelRect(bounds), confidence: Float(mean { $0.score }), motion: motion,
                               outline: sample.outline?.map(point))
        }
    }
}
