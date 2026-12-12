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

    func split(before frame: Int) -> (left: Self, right: Self)? {
        guard frame > trim.first, frame <= trim.last else { return nil }
        let left = subcut(id: id, bounds: ClipTrim(first: bounds.first, last: frame - 1),
                          trim: ClipTrim(first: trim.first, last: frame - 1))
        let right = subcut(id: UUID(), bounds: ClipTrim(first: frame, last: bounds.last),
                           trim: ClipTrim(first: frame, last: trim.last))
        return (left, right)
    }

    private func subcut(id: UUID, bounds: ClipTrim, trim: ClipTrim) -> Self {
        let frames = bounds.first...bounds.last
        let tracking = self.tracking?.keepingSeed(in: frames)
        var cinema = cinematic
        if let target = cinema.target, !frames.contains(target.frameIndex) { cinema.target = nil }
        if let edit = cinema.edit {
            let anchor = edit.manualTarget?.frameIndex ?? edit.subject?.samples.first?.frameIndex ?? self.bounds.first
            if frames.contains(anchor) {
                cinema.edit = CinematicEdit(plan: edit.plan, subject: edit.subject?.keepingSeed(in: frames),
                                             manualTarget: edit.manualTarget, trackerUsed: edit.trackerUsed)
            } else {
                cinema.edit = nil
                cinema.enabled = false
            }
        }
        return Self(id: id, bounds: bounds, trim: trim, tracking: tracking, cinematic: cinema, sourceID: sourceID,
                    gapBefore: id == self.id ? gapBefore : nil)
    }
}
