import CoreGraphics

/// Maps normalized, oriented video coordinates to the clipped preview.
struct ViewportTransform {
    let translation: CGVector
    let zoom: CGFloat

    static let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)

    private var normalized: CGAffineTransform {
        let inset = (1 - zoom) / 2
        return makeTransform(dx: inset + translation.dx * zoom, dy: inset + translation.dy * zoom)
    }

    func visibleRegion(for source: CGRect) -> CGRect {
        source.applying(normalized)
    }

    func sourceRegion(for visible: CGRect) -> CGRect {
        visible.applying(normalized.inverted()).intersection(Self.bounds)
    }

    func centered(in size: CGSize) -> CGAffineTransform {
        makeTransform(dx: translation.dx * zoom * size.width, dy: translation.dy * zoom * size.height)
    }

    private func makeTransform(dx: CGFloat, dy: CGFloat) -> CGAffineTransform {
        CGAffineTransform(a: zoom, b: 0, c: 0, d: zoom, tx: dx, ty: dy)
    }
}
