import CoreGraphics

enum RegionSelection {
    enum Edge { case minimum, maximum }
    enum Drag {
        case draw, move, resize(horizontal: Edge?, vertical: Edge?)
    }

    static func drag(at point: CGPoint, in rect: CGRect?, tolerance: CGSize) -> Drag {
        guard let rect, rect.insetBy(dx: -tolerance.width, dy: -tolerance.height).contains(point) else { return .draw }
        let horizontal = edge(point.x, min: rect.minX, max: rect.maxX, tolerance: tolerance.width)
        let vertical = edge(point.y, min: rect.minY, max: rect.maxY, tolerance: tolerance.height)
        if horizontal != nil || vertical != nil { return .resize(horizontal: horizontal, vertical: vertical) }
        return rect.contains(point) ? .move : .draw
    }

    static func update(_ operation: Drag, region: CGRect?, start: CGPoint, end: CGPoint, minimum: CGSize) -> CGRect {
        let bounds = ViewportTransform.bounds
        switch operation {
        case .draw:
            let x = drawingAxis(start.x, end.x, minimum: minimum.width)
            let y = drawingAxis(start.y, end.y, minimum: minimum.height)
            return CGRect(x: x.lowerBound, y: y.lowerBound, width: x.upperBound - x.lowerBound, height: y.upperBound - y.lowerBound)
        case .move:
            guard let region else { return .zero }
            return CGRect(x: clamp(region.minX + end.x - start.x, 0, bounds.maxX - region.width),
                          y: clamp(region.minY + end.y - start.y, 0, bounds.maxY - region.height),
                          width: region.width, height: region.height)
        case let .resize(horizontal, vertical):
            guard let region else { return .zero }
            let x = resizedAxis(region.minX...region.maxX, horizontal, end.x - start.x, minimum.width)
            let y = resizedAxis(region.minY...region.maxY, vertical, end.y - start.y, minimum.height)
            return CGRect(x: x.lowerBound, y: y.lowerBound, width: x.upperBound - x.lowerBound, height: y.upperBound - y.lowerBound)
        }
    }

    private static func edge(_ value: CGFloat, min: CGFloat, max: CGFloat, tolerance: CGFloat) -> Edge? {
        let lower = abs(value - min)
        let upper = abs(value - max)
        // Reserve an interior drag area even when the selection is very small.
        let band = Swift.min(tolerance, (max - min) / 3)
        guard Swift.min(lower, upper) <= band else { return nil }
        return lower <= upper ? .minimum : .maximum
    }

    private static func drawingAxis(_ start: CGFloat, _ end: CGFloat, minimum: CGFloat) -> ClosedRange<CGFloat> {
        let a = clamp(start, 0, 1)
        let b = clamp(end, 0, 1)
        let length = min(1, max(minimum, abs(b - a)))
        let lower = clamp(min(a, b), 0, 1 - length)
        return lower...(lower + length)
    }

    private static func resizedAxis(
        _ interval: ClosedRange<CGFloat>, _ edge: Edge?, _ delta: CGFloat, _ minimum: CGFloat
    ) -> ClosedRange<CGFloat> {
        let low = interval.lowerBound
        let high = interval.upperBound
        let minimum = min(minimum, high - low)
        switch edge {
        case .minimum: return clamp(low + delta, 0, high - minimum)...high
        case .maximum: return low...clamp(high + delta, low + minimum, 1)
        case nil: return interval
        }
    }

    private static func clamp(_ value: CGFloat, _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
        min(max(lower, value), upper)
    }
}
