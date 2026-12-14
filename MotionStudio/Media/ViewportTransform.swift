import CoreGraphics

enum StabilizationEdges: String, CaseIterable, Codable, Identifiable {
    case fill, black

    var id: Self { self }
    var title: String { self == .fill ? "여백 채우기" : "검은 여백" }
}

struct StabilizationViewport {
    static let zoomRange = 1.0...2.5
    let zoom: CGFloat
    let edges: StabilizationEdges

    init(zoom: CGFloat, edges: StabilizationEdges) {
        self.edges = edges
        let minimum = CGFloat(Self.zoomRange.lowerBound)
        let maximum = CGFloat(Self.zoomRange.upperBound)
        let requested = zoom.isFinite ? max(minimum, zoom) : minimum
        self.zoom = min(maximum, requested)
    }

    var cropMargin: CGFloat { (1 - 1 / zoom) / 2 }

    func transform(translation: CGVector) -> ViewportTransform {
        .init(translation: translation, zoom: zoom)
    }
}

/// Maps normalized, oriented video coordinates to the clipped preview.
struct ViewportTransform {
    struct ReflectedTile {
        let extent: CGRect
        let xSign: CGFloat
        let ySign: CGFloat

        func transform(from original: CGRect) -> CGAffineTransform {
            CGAffineTransform(a: xSign, b: 0, c: 0, d: ySign,
                              tx: extent.midX - xSign * original.midX, ty: extent.midY - ySign * original.midY)
        }
    }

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

    func visiblePoint(for source: CGPoint) -> CGPoint { source.applying(normalized) }

    func coreImageTransform(in extent: CGRect) -> CGAffineTransform {
        makeTransform(dx: extent.midX * (1 - zoom) + translation.dx * zoom * extent.width,
                      dy: extent.midY * (1 - zoom) - translation.dy * zoom * extent.height)
    }

    func centered(in size: CGSize) -> CGAffineTransform {
        makeTransform(dx: translation.dx * zoom * size.width, dy: translation.dy * zoom * size.height)
    }

    static func reflectedTiles(around frame: CGRect, covering output: CGRect) -> [ReflectedTile] {
        var tiles: [ReflectedTile] = []
        for y in -1...1 {
            for x in -1...1 where x != 0 || y != 0 {
                let tile = frame.offsetBy(dx: CGFloat(x) * frame.width, dy: CGFloat(y) * frame.height)
                if tile.intersects(output) {
                    tiles.append(ReflectedTile(extent: tile, xSign: x == 0 ? 1 : -1, ySign: y == 0 ? 1 : -1))
                }
            }
        }
        return tiles
    }

    static func edgeSoftness(for frame: CGRect, in output: CGRect) -> CGFloat {
        let gap = max(0, frame.minX - output.minX, output.maxX - frame.maxX,
                      frame.minY - output.minY, output.maxY - frame.maxY)
        return min(22, gap * 0.045)
    }

    private func makeTransform(dx: CGFloat, dy: CGFloat) -> CGAffineTransform {
        CGAffineTransform(a: zoom, b: 0, c: 0, d: zoom, tx: dx, ty: dy)
    }
}
