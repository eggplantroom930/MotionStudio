import CoreGraphics

enum StabilizationEdges: String, CaseIterable, Codable, Identifiable {
    case fill, black

    var id: Self { self }
    var title: String { self == .fill ? "자동 채우기" : "검은 여백 허용" }
}

struct StabilizationViewport {
    static let zoomRange = 1.0...2.5
    let zoom: CGFloat
    let edges: StabilizationEdges

    init(zoom: CGFloat, edges: StabilizationEdges, maximumShift: CGFloat = 0) {
        self.edges = edges
        let minimum = CGFloat(Self.zoomRange.lowerBound)
        let maximum = CGFloat(Self.zoomRange.upperBound)
        let requested = zoom.isFinite ? max(minimum, zoom) : minimum
        let required = edges == .fill ? 1 / max(1 / maximum, 1 - 2 * maximumShift) : minimum
        self.zoom = min(maximum, max(requested, required))
    }

    var cropMargin: CGFloat { (1 - 1 / zoom) / 2 }

    func transform(translation: CGVector) -> ViewportTransform {
        guard edges == .fill else { return .init(translation: translation, zoom: zoom) }
        return ViewportTransform(
            translation: CGVector(dx: max(-cropMargin, min(cropMargin, translation.dx)),
                                  dy: max(-cropMargin, min(cropMargin, translation.dy))), zoom: zoom
        )
    }
}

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

    func sourcePoint(for visible: CGPoint) -> CGPoint { visible.applying(normalized.inverted()) }

    func coreImageTransform(in extent: CGRect) -> CGAffineTransform {
        makeTransform(dx: extent.midX * (1 - zoom) + translation.dx * zoom * extent.width,
                      dy: extent.midY * (1 - zoom) - translation.dy * zoom * extent.height)
    }

    func centered(in size: CGSize) -> CGAffineTransform {
        makeTransform(dx: translation.dx * zoom * size.width, dy: translation.dy * zoom * size.height)
    }

    private func makeTransform(dx: CGFloat, dy: CGFloat) -> CGAffineTransform {
        CGAffineTransform(a: zoom, b: 0, c: 0, d: zoom, tx: dx, ty: dy)
    }
}
