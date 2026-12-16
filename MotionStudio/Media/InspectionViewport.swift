import CoreGraphics

/// A viewing transform applied after the edit compositor, in preview coordinates.
struct InspectionViewport: Equatable {
    var scale: CGFloat = 1
    var offset: CGPoint = .zero

    func magnified(by magnification: CGFloat, at anchor: CGPoint) -> Self {
        transformed(by: magnification, from: anchor, to: anchor)
    }

    func transformed(by magnification: CGFloat, from start: CGPoint, to current: CGPoint) -> Self {
        guard magnification.isFinite, magnification > 0 else { return self }
        guard [start.x, start.y, current.x, current.y].allSatisfy(\.isFinite) else { return self }
        let next = min(6, max(1, scale * magnification))
        let ratio = next / scale
        return Self(scale: next, offset: CGPoint(
            x: min(0, max(1 - next, current.x - (start.x - offset.x) * ratio)),
            y: min(0, max(1 - next, current.y - (start.y - offset.y) * ratio))
        ))
    }
}
