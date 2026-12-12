import AVFoundation

struct TimelineSource: Codable, Equatable, Identifiable {
    struct Look: Codable, Equatable {
        var masks: PlateTrackResult?
        var camera: CameraStabilization?
        var cameraEnabled = false
        var framing = StabilizationFraming()
    }

    var id = UUID()
    let fileName: String
    let duration: MediaTimestamp
    let firstTime: MediaTimestamp?
    let frameCount: Int
    let width: Int
    let height: Int
    let frameRate: Double?
    let hasAudio: Bool

    init(clip: VideoClip) {
        fileName = clip.asset.url.lastPathComponent
        duration = MediaTimestamp(ClipTrim.entire(clip.frames).timeRange(in: clip).duration)
        firstTime = clip.frames.timestamps.first.map(MediaTimestamp.init)
        frameCount = clip.frames.timestamps.count
        width = clip.metadata.displayWidth
        height = clip.metadata.displayHeight
        frameRate = clip.metadata.nominalFrameRate
        hasAudio = clip.metadata.hasAudio
    }

    static func key(_ sourceID: UUID?) -> String { sourceID?.uuidString ?? "primary" }
}

struct EditSequence: Equatable {
    struct Placement: Identifiable {
        let cut: CutSegment
        let start: CMTime
        let duration: CMTime
        var end: CMTime { CMTimeAdd(start, duration) }
        var id: UUID { cut.id }
    }

    var cuts: [CutSegment]
    var tailGap: MediaTimestamp?

    var placements: [Placement] {
        var time = CMTime.zero
        return cuts.map { cut in
            let start = CMTimeAdd(time, cut.gapBefore?.time ?? .zero)
            let placement = Placement(cut: cut, start: start, duration: cut.duration?.time ?? .zero)
            time = placement.end
            return placement
        }
    }

    var duration: CMTime { CMTimeAdd(placements.last?.end ?? .zero, tailGap?.time ?? .zero) }

    mutating func remove(_ id: UUID, ripple: Bool) {
        guard let index = cuts.firstIndex(where: { $0.id == id }) else { return }
        let removed = cuts.remove(at: index)
        let gap = CMTimeAdd(removed.gapBefore?.time ?? .zero, ripple ? .zero : (removed.duration?.time ?? .zero))
        if index < cuts.count {
            cuts[index].gapBefore = timestamp(CMTimeAdd(cuts[index].gapBefore?.time ?? .zero, gap))
        } else {
            tailGap = timestamp(CMTimeAdd(tailGap?.time ?? .zero, gap))
        }
    }

    mutating func duplicate(_ id: UUID) -> UUID? {
        guard let index = cuts.firstIndex(where: { $0.id == id }) else { return nil }
        var copy = cuts[index]
        copy.id = UUID()
        copy.gapBefore = nil
        cuts.insert(copy, at: index + 1)
        return copy.id
    }

    mutating func move(_ id: UUID, before target: UUID?) {
        guard id != target, let from = cuts.firstIndex(where: { $0.id == id }),
              target == nil || cuts.contains(where: { $0.id == target }) else { return }
        var moved = cuts.remove(at: from)
        if let gap = moved.gapBefore {
            if from < cuts.count { cuts[from].gapBefore = timestamp(CMTimeAdd(cuts[from].gapBefore?.time ?? .zero, gap.time)) }
            else { tailGap = timestamp(CMTimeAdd(tailGap?.time ?? .zero, gap.time)) }
        }
        moved.gapBefore = nil
        let destination = cuts.firstIndex { $0.id == target } ?? cuts.count
        cuts.insert(moved, at: destination)
    }

    private func timestamp(_ time: CMTime) -> MediaTimestamp? { time > .zero ? MediaTimestamp(time) : nil }
}
