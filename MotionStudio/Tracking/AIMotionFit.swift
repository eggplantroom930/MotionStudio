import CoreGraphics

/// Robust similarity fit in tracker raster pixels. Pairs are enumerated to make
/// the same point predictions produce the same result across analyses.
struct AIMotionFit {
    struct Match {
        let origin: CGPoint
        let observed: CGPoint
        let confidence: Float
    }

    let a: CGFloat
    let b: CGFloat
    let tx: CGFloat
    let ty: CGFloat
    let inliers: Int
    let meanError: CGFloat
    let confidence: Float

    var scale: CGFloat { hypot(a, b) }

    func apply(_ point: CGPoint) -> CGPoint {
        CGPoint(x: a * point.x - b * point.y + tx, y: b * point.x + a * point.y + ty)
    }

    static func fit(_ matches: [Match]) -> Self? {
        guard matches.count >= 4 else { return nil }
        let allowedError: CGFloat = 3
        var best: [Match] = []
        var bestScore: Float = 0
        for first in 0..<(matches.count - 1) {
            for second in (first + 1)..<matches.count {
                guard let hypothesis = solve([matches[first], matches[second]]) else { continue }
                let inliers = matches.filter { distance(hypothesis.apply($0.origin), $0.observed) <= allowedError }
                let score = inliers.reduce(Float.zero) { $0 + $1.confidence }
                if inliers.count > best.count || (inliers.count == best.count && score > bestScore) {
                    best = inliers
                    bestScore = score
                }
            }
        }
        guard best.count >= 4, best.count * 2 >= matches.count, let fitted = solve(best) else { return nil }
        let error = best.reduce(CGFloat.zero) { $0 + distance(fitted.apply($1.origin), $1.observed) } / CGFloat(best.count)
        return Self(a: fitted.a, b: fitted.b, tx: fitted.tx, ty: fitted.ty, inliers: best.count,
                    meanError: error, confidence: bestScore / Float(best.count))
    }

    private static func solve(_ matches: [Match]) -> Self? {
        let n = CGFloat(matches.count)
        let source = CGPoint(x: matches.reduce(0) { $0 + $1.origin.x } / n,
                             y: matches.reduce(0) { $0 + $1.origin.y } / n)
        let target = CGPoint(x: matches.reduce(0) { $0 + $1.observed.x } / n,
                             y: matches.reduce(0) { $0 + $1.observed.y } / n)
        var dot: CGFloat = 0, cross: CGFloat = 0, energy: CGFloat = 0
        for match in matches {
            let x = match.origin.x - source.x, y = match.origin.y - source.y
            let u = match.observed.x - target.x, v = match.observed.y - target.y
            dot += x * u + y * v
            cross += x * v - y * u
            energy += x * x + y * y
        }
        guard energy > 1 else { return nil }
        let a = dot / energy, b = cross / energy
        guard (0.16...6).contains(hypot(a, b)) else { return nil }
        return Self(a: a, b: b, tx: target.x - a * source.x + b * source.y,
                    ty: target.y - b * source.x - a * source.y, inliers: matches.count, meanError: 0, confidence: 0)
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
}
