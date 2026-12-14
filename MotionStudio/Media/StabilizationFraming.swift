import CoreGraphics
import CoreMedia

struct StabilizationFraming: Codable, Equatable {
    enum Placement: String, Codable, CaseIterable, Identifiable {
        case original, fixed, move

        var id: Self { self }
        var title: String {
            switch self {
            case .original: "시작 위치"
            case .fixed: "지정 위치"
            case .move: "A → B 이동"
            }
        }
    }

    var placement: Placement = .original
    var subject = CGPoint(x: 0.5, y: 0.5)
    var start = CGPoint(x: 0.5, y: 0.5)
    var end = CGPoint(x: 0.5, y: 0.5)
    var startTime: MediaTimestamp?
    var endTime: MediaTimestamp?
    var usesCropRoom = false
    var cropRoomStrength = 0.75

    func destination(at time: CMTime, first: CMTime, last: CMTime, original: CGPoint, zoom: CGFloat) -> CGPoint {
        switch placement {
        case .original:
            return CGPoint(x: 0.5 + (original.x - 0.5) * zoom, y: 0.5 + (original.y - 0.5) * zoom)
        case .fixed:
            return start
        case .move:
            let a = min(last, max(first, startTime?.time ?? first))
            let b = min(last, max(a, endTime?.time ?? last))
            let duration = CMTimeSubtract(b, a).seconds
            guard duration.isFinite, duration > 0 else { return time < b ? start : end }
            let t = min(1, max(0, CMTimeSubtract(time, a).seconds / duration))
            let easing = t * t * (3 - 2 * t)
            return CGPoint(x: start.x + (end.x - start.x) * easing,
                           y: start.y + (end.y - start.y) * easing)
        }
    }

    /// Limits each axis independently, with unit slope where the easing starts.
    func reframe(_ requested: CGFloat, margin: CGFloat) -> CGFloat {
        guard usesCropRoom, cropRoomStrength > 0, margin > 0 else { return requested }
        let knee = margin * 0.6
        let magnitude = abs(requested)
        guard magnitude > knee else { return requested }
        let softRange = margin - knee
        let eased = margin - softRange * exp(-(magnitude - knee) / softRange)
        let sign: CGFloat = requested < 0 ? -1 : 1
        return requested + (eased * sign - requested) * min(1, cropRoomStrength)
    }

    static func unitPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(1, max(0, point.x)), y: min(1, max(0, point.y)))
    }
}

/// Projective transform from a unit subject box to its four tracked corners.
struct SubjectCoordinates {
    private let x: CGFloat
    private let y: CGFloat
    private let a: CGFloat
    private let b: CGFloat
    private let d: CGFloat
    private let e: CGFloat
    private let g: CGFloat
    private let h: CGFloat

    init?(corners: [CGPoint]) {
        guard corners.count == 4 else { return nil }
        let topLeft = corners[0], topRight = corners[1], bottomRight = corners[2], bottomLeft = corners[3]
        let dx1 = topRight.x - bottomRight.x, dx2 = bottomLeft.x - bottomRight.x
        let dy1 = topRight.y - bottomRight.y, dy2 = bottomLeft.y - bottomRight.y
        let dx3 = topLeft.x - topRight.x + bottomRight.x - bottomLeft.x
        let dy3 = topLeft.y - topRight.y + bottomRight.y - bottomLeft.y
        let determinant = dx1 * dy2 - dx2 * dy1
        guard abs(determinant) > 0.000000001 else { return nil }
        g = (dx3 * dy2 - dx2 * dy3) / determinant
        h = (dx1 * dy3 - dx3 * dy1) / determinant
        x = topLeft.x
        y = topLeft.y
        a = topRight.x * (1 + g) - x
        b = bottomLeft.x * (1 + h) - x
        d = topRight.y * (1 + g) - y
        e = bottomLeft.y * (1 + h) - y
    }

    func project(_ unit: CGPoint) -> CGPoint {
        let divisor = 1 + g * unit.x + h * unit.y
        return CGPoint(x: (x + a * unit.x + b * unit.y) / divisor,
                       y: (y + d * unit.x + e * unit.y) / divisor)
    }

    func unproject(_ point: CGPoint) -> CGPoint? {
        let m = a - point.x * g, n = b - point.x * h
        let p = d - point.y * g, q = e - point.y * h
        let determinant = m * q - n * p
        guard abs(determinant) > 0.000000001 else { return nil }
        let u = point.x - x, v = point.y - y
        return CGPoint(x: (u * q - n * v) / determinant, y: (m * v - p * u) / determinant)
    }
}
