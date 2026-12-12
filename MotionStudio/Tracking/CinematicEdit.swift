import AVFoundation

struct CinematicEdit: Codable, Equatable {
    let plan: CinematicPlan
    let subject: TrackingResult?

    enum Stage: String {
        case subject = "피사체 추적", background = "배경 안정화", framing = "화면 범위 계산"
    }

    static func analyze(clip: VideoClip, startFrame: Int, selection: SubjectSelection?, preview: CGImage?,
                        framing: StabilizationFraming,
                        progress: @MainActor (Stage, TrackingProgress) -> Void) async throws -> (Self, TrackingPreview?) {
        let frameCount = clip.frames.timestamps.count
        let available = frameCount - startFrame
        var subject: TrackingResult?
        var motion: TrackingPreview?

        await progress(.subject, TrackingProgress(processed: 0, total: max(1, available)))
        var target = selection
        if target == nil, let preview, let recommended = try? await SubjectSuggestion.suggest(in: preview) {
            target = SubjectSelection(shape: .rectangle, bounds: recommended)
        }
        try Task.checkCancellation()
        if let target, available > 1 {
            let tracked = try await TrackingEngine.track(clip: clip, startFrame: startFrame,
                                                         displayRegion: target.bounds, displayOutline: target.trackingOutline,
                                                         mode: .opticalFlowAccurate) { progress(.subject, $0) }
            let minimum = min(8, max(1, available / 4))
            if tracked.samples.filter({ $0.state == .tracked }).count >= minimum {
                subject = tracked
                motion = try await TrackingPreview.prepare(result: tracked, geometry: clip.geometry)
            }
        }

        await progress(.background, TrackingProgress(processed: 0, total: frameCount))
        let camera = try await CameraStabilization.analyze(clip: clip, useBackgroundFeatures: true, excluding: subject) {
            progress(.background, $0)
        }
        await progress(.framing, TrackingProgress(processed: 0, total: frameCount))
        let plan = try CinematicPlan.make(clip: clip, tracking: motion, camera: camera, framing: framing)
        return (CinematicEdit(plan: plan, subject: subject), motion)
    }
}
