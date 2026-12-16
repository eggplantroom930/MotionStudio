import AVFoundation

struct CinematicEdit: Codable, Equatable {
    struct Target: Codable, Equatable {
        let frameIndex: Int
        let selection: SubjectSelection
    }

    let plan: CinematicPlan
    let subject: TrackingResult?
    let manualTarget: Target?
    var trackerUsed: CinematicTracker?
    var analysisReport: TrackingAnalysisPipeline.Report?

    private enum AnalysisError: LocalizedError {
        case subjectLost

        var errorDescription: String? {
            "선택한 피사체를 충분히 추적하지 못했습니다. 피사체의 윤곽이 뚜렷한 프레임에서 영역을 다시 지정하세요."
        }
    }

    enum Stage: String {
        case subject = "피사체 추적", background = "배경 안정화", framing = "화면 범위 계산"
    }

    static func analyze(clip: VideoClip, startFrame: Int, selection: SubjectSelection?, preview: CGImage?, requireSubject: Bool = false,
                        framing: StabilizationFraming, frames frameRange: ClosedRange<Int>? = nil,
                        engine: CinematicTracker = .openCV, autoRecover: Bool = false,
                        pipeline: TrackingAnalysisPipeline? = nil,
                        checkpointSource: (directory: URL, source: URL)? = nil,
                        engineProgress: @MainActor (CinematicTracker) -> Void = { _ in },
                        progress: @MainActor (Stage, TrackingProgress) -> Void) async throws -> (Self, TrackingPreview?) {
        let frames = frameRange ?? 0...(clip.frames.timestamps.count - 1)
        guard frames.contains(startFrame) else { throw MediaError.frameUnavailable }
        let available = frames.upperBound - startFrame + 1
        var subject: TrackingResult?
        var motion: TrackingPreview?
        var actualEngine: CinematicTracker?
        var analysisReport: TrackingAnalysisPipeline.Report?

        await progress(.subject, TrackingProgress(processed: 0, total: max(1, available)))
        var target = selection
        if target == nil, let preview, let recommended = try? await SubjectSuggestion.suggest(in: preview) {
            target = SubjectSelection(shape: .rectangle, bounds: recommended)
        }
        try Task.checkCancellation()
        if let target, available > 1 {
            let tracked: TrackingResult
            let used: CinematicTracker
            if let pipeline {
                let checkpoint = try checkpointSource.map {
                    try TrackingAnalysisCheckpoint(directory: $0.directory, source: $0.source,
                        metadata: clip.metadata, selection: target, frames: startFrame...frames.upperBound, recover: autoRecover)
                }
                let (combined, selected, report) = try await pipeline.analyze(clip: clip, frames: startFrame...frames.upperBound,
                    selection: target, autoRecover: autoRecover, checkpoint: checkpoint) { backend, value in
                    engineProgress(backend)
                    progress(.subject, value)
                }
                tracked = combined
                used = selected
                analysisReport = report
            } else {
                (tracked, used) = try await CinematicTracker.analyze(clip: clip, start: startFrame, end: frames.upperBound,
                                                                    selection: target, requested: engine, autoRecover: autoRecover) { backend, value in
                    engineProgress(backend)
                    progress(.subject, value)
                }
            }
            let minimum = min(8, max(1, available / 4))
            if tracked.samples.filter({ $0.state == .tracked }).count >= minimum {
                subject = tracked
                actualEngine = used
                motion = try await TrackingPreview.prepare(result: tracked, geometry: clip.geometry)
            }
        }
        if (requireSubject || pipeline != nil), subject == nil { throw AnalysisError.subjectLost }

        await progress(.background, TrackingProgress(processed: 0, total: frames.count))
        let camera = try await CameraStabilization.analyze(clip: clip, useBackgroundFeatures: true, excluding: subject, frames: frames) {
            progress(.background, $0)
        }
        await progress(.framing, TrackingProgress(processed: 0, total: frames.count))
        let plan = try CinematicPlan.make(clip: clip, tracking: motion, camera: camera, framing: framing)
        let manualTarget = requireSubject ? selection.map { Target(frameIndex: startFrame, selection: $0) } : nil
        return (CinematicEdit(plan: plan, subject: subject, manualTarget: manualTarget,
                              trackerUsed: actualEngine, analysisReport: analysisReport), motion)
    }
}
