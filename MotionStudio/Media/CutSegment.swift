import Foundation

/// A non-destructive section of the shared source. Handles can only move within its split bounds.
struct CutSegment: Identifiable, Codable, Equatable {
    struct Cinematic: Codable, Equatable {
        var target: CinematicEdit.Target?
        var edit: CinematicEdit?
        var enabled = false
        var zoomLimit = CinematicPlan.defaultLimit
        var speedEnabled = true
    }

    var id = UUID()
    var bounds: ClipTrim
    var trim: ClipTrim
    var tracking: TrackingResult?
    var cinematic = Cinematic()
    var sourceID: UUID?
    var duration: MediaTimestamp?
    var sourceStart: MediaTimestamp?
    var gapBefore: MediaTimestamp?

    func split(before frame: Int, in sourceFrames: FrameIndex? = nil) -> (left: Self, right: Self)? {
        guard frame > trim.first, frame <= trim.last else { return nil }
        let left = subcut(id: id, bounds: ClipTrim(first: bounds.first, last: frame - 1),
                          trim: ClipTrim(first: trim.first, last: frame - 1), sourceFrames: sourceFrames)
        let right = subcut(id: UUID(), bounds: ClipTrim(first: frame, last: bounds.last),
                           trim: ClipTrim(first: frame, last: trim.last), sourceFrames: sourceFrames)
        return (left, right)
    }

    private func subcut(id: UUID, bounds: ClipTrim, trim: ClipTrim, sourceFrames: FrameIndex?) -> Self {
        let frames = bounds.first...bounds.last
        let tracking = self.tracking?.subset(in: frames)
        var cinema = cinematic
        if let target = cinema.target, !frames.contains(target.frameIndex) { cinema.target = nil }
        if let edit = cinema.edit {
            let plan = sourceFrames.map { edit.plan.subset(from: $0.timestamps[bounds.first], through: $0.timestamps[bounds.last]) } ?? edit.plan
            let manual = edit.manualTarget.flatMap { frames.contains($0.frameIndex) ? $0 : nil }
            cinema.edit = plan.keyframes.isEmpty ? nil : CinematicEdit(plan: plan, subject: edit.subject?.subset(in: frames),
                                                                        manualTarget: manual, trackerUsed: edit.trackerUsed)
            cinema.enabled = cinema.enabled && cinema.edit != nil
        }
        return Self(id: id, bounds: bounds, trim: trim, tracking: tracking, cinematic: cinema, sourceID: sourceID,
                    gapBefore: id == self.id ? gapBefore : nil)
    }
}
