import AVFoundation

enum CinematicTracker: String, Codable, CaseIterable, Identifiable {
    case highest, openCVFast, openCV, openCVSpatial, openCVXFeat, coTracker3, tapir, tapirStandard, tapirOnlineBoots
    case raftSmall, raftLarge
    case coTracker3Long
    var id: Self { self }

    var title: String {
        switch self {
        case .highest: "최고 품질 · 자동"
        case .openCVFast: "OpenCV 고속 LK"
        case .openCV: "OpenCV 고정밀"
        case .openCVSpatial: "OpenCV 입체 물체 · 자세 변화"
        case .openCVXFeat: "입체 물체 · XFeat 복귀 모델"
        case .coTracker3: "CoTracker3 Offline · 16프레임 구간"
        case .coTracker3Long: "CoTracker3 Offline · 32프레임 구간"
        case .tapir: "TAPIR (BootsTAPIR v2)"
        case .tapirStandard: "표준 TAPIR"
        case .tapirOnlineBoots: "Online BootsTAPIR · 구간 분석"
        case .raftSmall: "RAFT Small · 양방향 Optical Flow"
        case .raftLarge: "RAFT Large · 양방향 Optical Flow"
        }
    }

    var loadTitle: String {
        let load: String
        switch self {
        case .highest: load = "자동 · 가변"
        case .openCVFast: load = "1 · 가벼움"
        case .openCV: load = "2 · 균형"
        case .openCVSpatial, .openCVXFeat: load = "3 · 보통"
        case .tapirStandard: load = "4 · 무거움"
        case .coTracker3, .raftSmall: load = "5 · 고부하"
        case .tapir, .tapirOnlineBoots, .raftLarge: load = "6 · 매우 무거움"
        case .coTracker3Long: load = "7 · 긴 시간 문맥"
        }
        return "\(title) · \(load)"
    }

    var modelName: String? {
        switch self {
        case .coTracker3: "cotracker3"
        case .coTracker3Long: "cotracker3-32"
        case .tapir: "tapir"
        case .tapirStandard: "tapir-standard"
        case .tapirOnlineBoots: "tapir-online-boots"
        case .raftSmall: "raft-small"
        case .raftLarge: "raft-large"
        default: nil
        }
    }

    static let pointModels: [Self] = [.coTracker3, .tapir, .tapirStandard, .tapirOnlineBoots, .coTracker3Long]
    static let flowModels: [Self] = [.raftSmall, .raftLarge]
    var framesPerWindow: Int { self == .coTracker3Long ? 32 : 16 }

    static var available: [Self] {
        let classical: [Self] = [.highest, .openCVFast, .openCV, .openCVSpatial]
        #if MOTIONSTUDIO_AI
        let recovery: [Self] = TrackingMode.xfeatURL != nil ? [.openCVXFeat] : []
        return classical + recovery + (pointModels + flowModels).filter { $0.modelURL != nil }
        #else
        return classical
        #endif
    }

    var modelURL: URL? {
        guard let modelName else { return nil }
        return Bundle.main.url(forResource: modelName, withExtension: "onnx") ?? OptionalTrackingModels.installedURL(for: self)
    }

    static func analyze(clip: VideoClip, start: Int, end: Int, selection: SubjectSelection, requested: Self, autoRecover: Bool = false,
                        timeLimit: Int? = 90,
                        progress: @MainActor (Self, TrackingProgress) -> Void) async throws -> (TrackingResult, Self) {
        #if MOTIONSTUDIO_AI
        if requested.modelName != nil {
            return (try await AIPointTrackingEngine.track(clip: clip, frames: start...end, selection: selection,
                                                         engine: requested, autoRecover: autoRecover, timeLimit: timeLimit) {
                progress(requested, $0)
            }, requested)
        }
        #else
        if requested.modelName != nil { throw TrackingBackendError.unavailable }
        #endif
        func classical(_ candidate: Self) async throws -> TrackingResult {
            let mode: TrackingMode
            switch candidate {
            case .openCVFast: mode = .opticalFlowFast
            case .openCVSpatial: mode = .opticalFlowSpatial
            case .openCVXFeat: mode = .opticalFlowXFeat
            default: mode = .opticalFlowAccurate
            }
            return try await TrackingEngine.track(clip: clip, startFrame: start, displayRegion: selection.bounds,
                                                  displayOutline: selection.trackingOutline, mode: mode, through: end,
                                                  autoRecover: autoRecover) { progress(candidate, $0) }
        }

        var engine: Self = requested == .highest ? .openCV : requested
        var best = try await classical(engine)
        guard requested == .highest, best.termination == .targetLost || isUnstable(best) else { return (best, engine) }

        if TrackingMode.available.contains(.opticalFlowSpatial) {
            let candidate = try await classical(.openCVSpatial)
            if improves(candidate, on: best) { best = candidate; engine = .openCVSpatial }
        }
        #if MOTIONSTUDIO_AI
        if autoRecover, TrackingMode.xfeatURL != nil, best.termination == .targetLost {
            do {
                let candidate = try await classical(.openCVXFeat)
                if improves(candidate, on: best) { best = candidate; engine = .openCVXFeat }
            } catch { try Task.checkCancellation() }
        }
        if best.termination == .targetLost || isUnstable(best), end - start < 180 {
            if let candidate = [Self.tapirStandard, .coTracker3, .tapir].first(where: { $0.modelURL != nil }) {
                try Task.checkCancellation()
                do {
                    let alternative = try await AIPointTrackingEngine.track(clip: clip, frames: start...end, selection: selection,
                                                                           engine: candidate, autoRecover: autoRecover, timeLimit: timeLimit) {
                        progress(candidate, $0)
                    }
                    if improves(alternative, on: best) { best = alternative; engine = candidate }
                } catch {
                    try Task.checkCancellation()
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
