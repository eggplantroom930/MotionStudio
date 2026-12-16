import CoreGraphics
import CoreMedia

struct PixelRect: Codable, Equatable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    init(_ rect: CGRect) {
        x = Double(rect.minX)
        y = Double(rect.minY)
        width = Double(rect.width)
        height = Double(rect.height)
    }

    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

struct PixelPoint: Codable, Equatable {
    let x: Double
    let y: Double
}

struct TrackingMotion: Codable, Equatable {
    let corners: [PixelPoint]
    let reprojectionErrorPixels: Double
    let inlierCount: Int
    let candidateCount: Int
    let rotationDegrees: Double
    let scale: Double
    let reacquired: Bool
}

struct TrackSample: Codable, Equatable {
    enum State: String, Codable { case seed, tracked, lost }

    let frameIndex: Int
    let presentationTime: MediaTimestamp
    let state: State
    let bounds: PixelRect?
    let confidence: Float?
    let motion: TrackingMotion?
    let outline: [PixelPoint]?

    init(frameIndex: Int, presentationTime: MediaTimestamp, state: State, bounds: PixelRect?, confidence: Float?,
         motion: TrackingMotion? = nil, outline: [PixelPoint]? = nil) {
        self.frameIndex = frameIndex
        self.presentationTime = presentationTime
        self.state = state
        self.bounds = bounds
        self.confidence = confidence
        self.motion = motion
        self.outline = outline
    }
}

struct TrackingResult: Codable, Equatable {
    enum Termination: String, Codable { case endOfClip, targetLost }

    func subset(in frames: ClosedRange<Int>) -> Self? {
        let included = samples.drop { $0.frameIndex < frames.lowerBound }.prefix { $0.frameIndex <= frames.upperBound }
        // A cut can start inside an unresolved gap and still have usable tracking later.
        var kept = Array(included.drop { $0.bounds == nil })
        guard let first = kept.first else { return nil }
        kept[0] = TrackSample(frameIndex: first.frameIndex, presentationTime: first.presentationTime, state: .seed,
                              bounds: first.bounds, confidence: nil, motion: first.motion, outline: first.outline)
        return Self(source: source, termination: kept.last?.state == .lost ? .targetLost : .endOfClip, samples: kept)
    }

    let schemaVersion = 1
    let coordinateSpace = "encodedPixelsTopLeft"
    let source: VideoMetadata
    let termination: Termination
    let samples: [TrackSample]

    enum CodingKeys: String, CodingKey {
        case schemaVersion, coordinateSpace, source, termination, samples
    }

    var recoveredCount: Int {
        zip(samples, samples.dropFirst()).reduce(0) { count, pair in
            count + (pair.0.state == .lost && pair.1.state == .tracked ? 1 : 0)
        }
    }

    var hasTrackedFrames: Bool {
        samples.dropFirst().contains { $0.state == .tracked }
    }

    func sample(at frameIndex: Int) -> TrackSample? {
        guard let first = samples.first else { return nil }
        let offset = frameIndex - first.frameIndex
        return samples.indices.contains(offset) ? samples[offset] : nil
    }

    func replacingSuffix(with correction: TrackingResult, timestamps: [CMTime] = []) -> TrackingResult {
        guard let start = correction.samples.first?.frameIndex else { return self }
        let prefix = Array(samples.prefix { $0.frameIndex < start })
        var gap: [TrackSample] = []
        if let last = prefix.last, last.frameIndex + 1 < start, timestamps.indices.contains(start) {
            gap = ((last.frameIndex + 1)..<start).map { index in
                TrackSample(frameIndex: index, presentationTime: MediaTimestamp(timestamps[index]), state: .lost,
                            bounds: nil, confidence: 0)
            }
        }
        return TrackingResult(source: source, termination: correction.termination,
                              samples: prefix + gap + correction.samples)
    }
}

struct TrackingProgress {
    let processed: Int
    let total: Int
    var detail: String?
}
