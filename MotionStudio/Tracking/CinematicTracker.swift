import AVFoundation

enum CinematicTracker: String, Codable, CaseIterable, Identifiable {
    case highest, openCV, coTracker3, tapir
    var id: Self { self }

    var title: String {
        switch self {
        case .highest: "최고 품질 · 자동"
        case .openCV: "OpenCV 고정밀"
        case .coTracker3: "CoTracker3"
        case .tapir: "TAPIR (BootsTAPIR v2)"
        }
    }

    var modelName: String? {
        switch self {
        case .coTracker3: "cotracker3"
        case .tapir: "tapir"
        default: nil
        }
    }

    static var available: [Self] {
        #if MOTIONSTUDIO_AI
        return [.highest, .openCV] + [Self.coTracker3, .tapir].filter { $0.modelURL != nil }
        #else
        return [.openCV]
        #endif
    }

    var modelURL: URL? { modelName.flatMap { Bundle.main.url(forResource: $0, withExtension: "onnx") } }

    static func analyze(clip: VideoClip, start: Int, end: Int, selection: SubjectSelection, requested: Self,
                        progress: @MainActor (Self, TrackingProgress) -> Void) async throws -> (TrackingResult, Self) {
        #if MOTIONSTUDIO_AI
        if requested.modelName != nil {
            return (try await AIPointTrackingEngine.track(clip: clip, frames: start...end, selection: selection, engine: requested) {
                progress(requested, $0)
            }, requested)
        }
        #endif
        var best = try await TrackingEngine.track(clip: clip, startFrame: start, displayRegion: selection.bounds,
                                                  displayOutline: selection.trackingOutline, mode: .opticalFlowAccurate, through: end) {
            progress(.openCV, $0)
        }
        var engine = Self.openCV
        #if MOTIONSTUDIO_AI
        if requested == .highest, best.termination == .targetLost || isUnstable(best) {
            for candidate in [Self.coTracker3, .tapir] where candidate.modelURL != nil {
                try Task.checkCancellation()
                do {
                    let alternative = try await AIPointTrackingEngine.track(clip: clip, frames: start...end, selection: selection,
                                                                           engine: candidate) { progress(candidate, $0) }
                    if improves(alternative, on: best) { best = alternative; engine = candidate }
                } catch {
                    try Task.checkCancellation()
                    // Automatic mode still has the validated classical result if a model cannot run.
                }
            }
        }
        #endif
        return (best, engine)
    }

    /// Scores normalized center acceleration and rejects a recovery that disagrees
    /// with the classical reference while that reference still sees the subject.
    static func improves(_ candidate: TrackingResult, on reference: TrackingResult) -> Bool {
        let tracked = candidate.samples.filter { $0.state == .tracked && ($0.confidence ?? 0) > 0 }
        let prior = reference.samples.filter { $0.state == .tracked && ($0.confidence ?? 0) > 0 }
        guard !tracked.isEmpty else { return false }
        let overlaps = prior.compactMap { sample -> Double? in
            guard let old = sample.bounds?.rect, !old.isEmpty,
                  let new = candidate.sample(at: sample.frameIndex), (new.confidence ?? 0) > 0,
                  let box = new.bounds?.rect else { return nil }
            return hypot(old.midX - box.midX, old.midY - box.midY) / max(1, hypot(old.width, old.height))
        }.sorted()
        if overlaps.count >= 4, overlaps[overlaps.count / 2] > 0.18 { return false }
        if tracked.count >= prior.count + 2 { return !isUnstable(candidate) }
        return tracked.count >= prior.count && isUnstable(reference) && !isUnstable(candidate)
    }

    private static func isUnstable(_ result: TrackingResult) -> Bool {
        let samples = result.samples
        for index in samples.indices.dropFirst(2) {
            let a = samples[index - 2], b = samples[index - 1], c = samples[index]
            guard let x = a.bounds?.rect, let y = b.bounds?.rect, let z = c.bounds?.rect else { continue }
            let dt = CMTimeSubtract(b.presentationTime.time, a.presentationTime.time).seconds
            let next = CMTimeSubtract(c.presentationTime.time, b.presentationTime.time).seconds
            guard dt > 0, next > 0, dt / next < 3, next / dt < 3 else { continue }
            let dx = z.midX - y.midX - (y.midX - x.midX) * next / dt
            let dy = z.midY - y.midY - (y.midY - x.midY) * next / dt
            if hypot(dx, dy) > 0.24 * max(hypot(y.width, y.height), 1) { return true }
        }
        return false
    }
}
