import CoreGraphics
import Foundation

enum PrivacyKind: String, Codable, CaseIterable, Identifiable {
    case plate, face, object
    var id: Self { self }
    var title: String {
        switch self {
        case .plate: "번호판"
        case .face: "얼굴"
        case .object: "수동 객체"
        }
    }
}

/// Vertices are normalized in the oriented source raster, with a top-left origin.
/// They do not include stabilization, player scaling, or the output crop.
struct PrivacyShape: Codable, Equatable {
    enum Form: String, Codable, CaseIterable, Identifiable {
        case rectangle, quad, circle, ellipse, polygon, freehand, bezier, brush
        var id: Self { self }
        var title: String {
            switch self {
            case .rectangle: "직사각형"
            case .quad: "자유사각형"
            case .circle: "원"
            case .ellipse: "타원"
            case .polygon: "다각형"
            case .freehand: "자유곡선"
            case .bezier: "베지어"
            case .brush: "브러시"
            }
        }
    }

    var form: Form
    var vertices: [CGPoint]
    var brushWidth: CGFloat? = nil

    init(_ rect: CGRect, form: Form = .rectangle) {
        self.form = form
        vertices = [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY),
        ]
    }

    var bounds: CGRect {
        guard let first = vertices.first else { return .zero }
        let ranges = vertices.reduce((first, first)) { extrema, point in
            (CGPoint(x: min(extrema.0.x, point.x), y: min(extrema.0.y, point.y)),
             CGPoint(x: max(extrema.1.x, point.x), y: max(extrema.1.y, point.y)))
        }
        let rect = CGRect(x: ranges.0.x, y: ranges.0.y, width: ranges.1.x - ranges.0.x, height: ranges.1.y - ranges.0.y)
        let radius = form == .brush ? (brushWidth ?? 0.025) / 2 : 0
        return rect.insetBy(dx: -radius, dy: -radius)
    }

    var isDrawable: Bool {
        vertices.count >= (form == .brush ? 2 : 3) && vertices.count <= 256 &&
            vertices.allSatisfy { $0.x.isFinite && $0.y.isFinite } && !bounds.isEmpty
    }

    func mapping(_ transform: (CGPoint) -> CGPoint) -> Self {
        var next = self
        next.vertices = vertices.map(transform)
        return next
    }

    func fitted(to rect: CGRect) -> Self {
        let source = bounds
        guard !source.isEmpty else { return Self(rect, form: form) }
        return mapping {
            CGPoint(x: rect.minX + ($0.x - source.minX) * rect.width / source.width,
                    y: rect.minY + ($0.y - source.minY) * rect.height / source.height)
        }
    }

    func path(mapping transform: (CGPoint) -> CGPoint) -> CGPath {
        let points = vertices.map(transform)
        let path = CGMutablePath()
        guard let first = points.first, isDrawable else { return path }
        if form == .brush {
            path.addLines(between: points)
            let a = transform(.zero), b = transform(CGPoint(x: brushWidth ?? 0.025, y: 0))
            return path.copy(strokingWithWidth: max(1e-6, hypot(a.x - b.x, a.y - b.y)), lineCap: .round, lineJoin: .round, miterLimit: 1)
        }
        if form == .circle {
            let box = CGPath(rect: bounds, transform: nil).boundingBoxOfPath
            let a = transform(CGPoint(x: box.minX, y: box.minY)), b = transform(CGPoint(x: box.maxX, y: box.maxY))
            let diameter = min(abs(a.x - b.x), abs(a.y - b.y))
            path.addEllipse(in: CGRect(x: (a.x + b.x - diameter) / 2, y: (a.y + b.y - diameter) / 2, width: diameter, height: diameter))
        } else if form == .ellipse, points.count == 4 {
            let second = points[1], fourth = points[3]
            let matrix = CGAffineTransform(a: second.x - first.x, b: second.y - first.y,
                                           c: fourth.x - first.x, d: fourth.y - first.y,
                                           tx: first.x, ty: first.y)
            path.addEllipse(in: CGRect(x: 0, y: 0, width: 1, height: 1), transform: matrix)
        } else if form == .bezier || form == .freehand {
            path.move(to: first)
            for index in points.indices {
                let previous = points[(index + points.count - 1) % points.count]
                let a = points[index], b = points[(index + 1) % points.count], next = points[(index + 2) % points.count]
                path.addCurve(to: b, control1: CGPoint(x: a.x + (b.x - previous.x) / 6, y: a.y + (b.y - previous.y) / 6),
                              control2: CGPoint(x: b.x - (next.x - a.x) / 6, y: b.y - (next.y - a.y) / 6))
            }
            path.closeSubpath()
        } else {
            path.addLines(between: points)
            path.closeSubpath()
        }
        return path
    }
}

struct PrivacyEffect: Codable, Equatable {
    enum Style: String, Codable, CaseIterable, Identifiable {
        case mosaic, gaussian, box, solid, surrounding, image
        var id: Self { self }
        var title: String {
            switch self {
            case .mosaic: "픽셀 모자이크"
            case .gaussian: "가우시안 블러"
            case .box: "박스 블러"
            case .solid: "단색 가림"
            case .surrounding: "주변색 가림"
            case .image: "이미지 또는 로고"
            }
        }
    }

    var style: Style = .solid
    var strength: Double = 100
    var opacity: Double = 1
    var blockWidth: Double = 36
    var blockHeight: Double = 36
    var automaticBlocks = true
    var lockBlockRatio = true
    var padding: Double = 8
    var feather: Double = 0
    var red: Double = 0
    var green: Double = 0
    var blue: Double = 0
    var artwork: Data? = nil

    var enabled: Bool {
        opacity > 0 && (style == .solid || style == .surrounding || (style == .image ? artwork != nil : strength > 0))
    }
    var mayExpose: Bool { !enabled || opacity < 1 || feather > 0 || [.mosaic, .gaussian, .box].contains(style) }

    enum Preset: String, CaseIterable, Identifiable {
        case light = "약하게", medium = "보통", strong = "강하게", opaque = "완전 가림"
        var id: Self { self }
        var effect: PrivacyEffect {
            switch self {
            case .light: PrivacyEffect(style: .mosaic, strength: 25)
            case .medium: PrivacyEffect(style: .mosaic, strength: 60)
            case .strong: PrivacyEffect(style: .mosaic)
            case .opaque: PrivacyEffect()
            }
        }
    }
}

struct PrivacySample: Codable, Equatable, Identifiable {
    enum State: String, Codable, Equatable {
        case detected, tracked, uncertain, lost, manual
        var title: String {
            switch self {
            case .detected: "감지됨"
            case .tracked: "추적됨"
            case .uncertain: "검토 필요"
            case .lost: "추적 실패"
            case .manual: "수동 키프레임"
            }
        }
    }

    var frame: Int
    var shape: PrivacyShape?
    var confidence: Float?
    var state: State
    var effect: PrivacyEffect? = nil
    var id: Int { frame }
}

struct PrivacyMask: Codable, Equatable, Identifiable {
    enum Interpolation: String, Codable, CaseIterable, Identifiable {
        case linear = "선형", smooth = "부드럽게", hold = "고정"
        var id: Self { self }
    }

    var id = UUID()
    var name: String
    var kind: PrivacyKind
    var effect = PrivacyEffect()
    var enabled = true
    var locked = false
    var inverted = false
    var interpolation = Interpolation.linear
    var trackingMode = TrackingMode.vision
    /// In source frame order, with at most one record per frame.
    var samples: [PrivacySample]

    func sample(at frame: Int) -> PrivacySample? {
        let index = index(atOrAfter: frame)
        if index < samples.count, samples[index].frame == frame { return samples[index] }
        guard index > 0, index < samples.count else { return nil }
        let previous = samples[index - 1], next = samples[index]
        guard previous.state == .manual, next.state == .manual, let a = previous.shape, let b = next.shape else { return nil }
        guard a.form == b.form, a.vertices.count == b.vertices.count, interpolation != .hold else {
            return PrivacySample(frame: frame, shape: a, confidence: nil, state: .manual, effect: previous.effect)
        }
        let fraction = Double(frame - previous.frame) / Double(next.frame - previous.frame)
        let weight = interpolation == .smooth ? fraction * fraction * (3 - 2 * fraction) : fraction
        var shape = a
        shape.vertices = zip(a.vertices, b.vertices).map { from, to in
            CGPoint(x: from.x + (to.x - from.x) * weight, y: from.y + (to.y - from.y) * weight)
        }
        var style = previous.effect ?? effect
        let endEffect = next.effect ?? effect
        style.strength += (endEffect.strength - style.strength) * weight
        return PrivacySample(frame: frame, shape: shape, confidence: nil, state: .manual, effect: style)
    }

    mutating func set(_ sample: PrivacySample) {
        let index = index(atOrAfter: sample.frame)
        if index < samples.count, samples[index].frame == sample.frame { samples[index] = sample }
        else { samples.insert(sample, at: index) }
    }

    private func index(atOrAfter frame: Int) -> Int {
        var lower = 0
        var upper = samples.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if samples[middle].frame < frame { lower = middle + 1 } else { upper = middle }
        }
        return lower
    }
}

struct PrivacyLayer {
    let shape: PrivacyShape
    let effect: PrivacyEffect
    let inverted: Bool
}

struct PrivacyCoverage: Codable, Equatable {
    let kind: PrivacyKind
    let frames: ClosedRange<Int>
    /// A scan limited to a region cannot mark the whole frame as analyzed.
    let roi: CGRect?
}

struct PlateTrackResult: Codable, Equatable {
    // Keep the 2.8 representation decodable and render legacy masks unchanged.
    var regions: [[CGRect]] = []
    var objects: [PrivacyMask]? = nil
    var coverage: [PrivacyCoverage]? = nil
    var reviewed: [ClosedRange<Int>]? = nil

    var hasDetections: Bool {
        (objects ?? []).contains { $0.enabled && $0.samples.contains { $0.shape != nil } } ||
            regions.contains { !$0.isEmpty }
    }

    func masks(at index: Int) -> [CGRect] {
        regions.indices.contains(index) ? regions[index] : []
    }

    func layers(at frame: Int) -> [PrivacyLayer] {
        (objects ?? []).compactMap { mask in
            guard mask.enabled, let sample = mask.sample(at: frame), let shape = sample.shape, shape.isDrawable else { return nil }
            return PrivacyLayer(shape: shape, effect: sample.effect ?? mask.effect, inverted: mask.inverted)
        }
    }

    var reviewKinds: [PrivacyKind] {
        let kinds = Set((coverage ?? []).map(\.kind))
        return PrivacyKind.allCases.filter { kinds.contains($0) }
    }

    func needsReview(at frame: Int) -> Bool {
        if (reviewed ?? []).contains(where: { $0.contains(frame) }) { return false }
        let checks = coverage ?? []
        if reviewKinds.contains(where: { kind in !checks.contains { $0.kind == kind && $0.roi == nil && $0.frames.contains(frame) } }) {
            return true
        }
        return (objects ?? []).contains { mask in
            guard mask.enabled, let sample = mask.sample(at: frame) else { return false }
            return sample.state == .uncertain || sample.state == .lost || (sample.effect ?? mask.effect).mayExpose
        }
    }

    func review(at frame: Int) -> Bool {
        needsReview(at: frame) || (hasDetections && !(reviewed ?? []).contains { $0.contains(frame) })
    }

    mutating func invalidateReview() { reviewed = nil }
}

extension PlateTrackResult {
    mutating func mergeAnalysis(_ analysis: Self) {
        var existing = objects ?? []
        var matched = Set<UUID>()
        for candidate in analysis.objects ?? [] {
            let incoming = candidate.samples.filter { $0.shape != nil }.prefix(12)
            let pair = existing.enumerated().compactMap { index, object -> (Int, CGFloat)? in
                guard object.kind == candidate.kind, !matched.contains(object.id) else { return nil }
                let score = incoming.compactMap { sample -> CGFloat? in
                    guard let before = object.sample(at: sample.frame)?.shape, let after = sample.shape else { return nil }
                    return PrivacyDetection.overlap(before.bounds, after.bounds)
                }.max() ?? 0
                return score > 0.45 ? (index, score) : nil
            }.max { $0.1 < $1.1 }

            if let index = pair?.0 {
                matched.insert(existing[index].id)
                guard !existing[index].locked else { continue }
                var samples = Dictionary(uniqueKeysWithValues: existing[index].samples.map { ($0.frame, $0) })
                for sample in candidate.samples where samples[sample.frame]?.state != .manual {
                    samples[sample.frame] = sample
                }
                existing[index].samples = samples.values.sorted { $0.frame < $1.frame }
            } else {
                existing.append(candidate)
                matched.insert(candidate.id)
            }
        }
        objects = existing
        var passes = coverage ?? []
        for pass in analysis.coverage ?? [] {
            passes.removeAll { $0.kind == pass.kind && $0.roi == pass.roi &&
                pass.frames.contains($0.frames.lowerBound) && pass.frames.contains($0.frames.upperBound) }
            passes.append(pass)
        }
        coverage = passes
        invalidateReview()
    }
}
