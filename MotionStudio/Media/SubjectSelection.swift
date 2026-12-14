import CoreGraphics
import Foundation

enum SubjectShape: String, CaseIterable, Codable, Identifiable {
    case rectangle, diamond, ellipse, triangle, quadrilateral

    var id: Self { self }
    var title: String {
        switch self {
        case .rectangle: "사각형"
        case .diamond: "마름모"
        case .ellipse: "타원"
        case .triangle: "삼각형"
        case .quadrilateral: "자유 사각형"
        }
    }
    var editsVertices: Bool { self == .diamond || self == .triangle || self == .quadrilateral }
}

struct SubjectSelection: Codable, Equatable {
    let shape: SubjectShape
    let vertices: [CGPoint]

    init(shape: SubjectShape, bounds: CGRect) {
        self.shape = shape
        let local: [CGPoint]
        switch shape {
        case .rectangle, .quadrilateral:
            local = [.zero, CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)]
        case .diamond:
            local = [CGPoint(x: 0.5, y: 0), CGPoint(x: 1, y: 0.5),
                     CGPoint(x: 0.5, y: 1), CGPoint(x: 0, y: 0.5)]
        case .triangle:
            local = [CGPoint(x: 0.5, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)]
        case .ellipse:
            local = (0..<24).map { index in
                let angle = 2 * CGFloat.pi * CGFloat(index) / 24
                return CGPoint(x: 0.5 + cos(angle) * 0.5, y: 0.5 + sin(angle) * 0.5)
            }
        }
        vertices = local.map { CGPoint(x: bounds.minX + $0.x * bounds.width, y: bounds.minY + $0.y * bounds.height) }
    }

    init?(trackedOutline points: [CGPoint]) {
        switch points.count {
        case 3: shape = .triangle
        case 4: shape = .quadrilateral
        case 24: shape = .ellipse
        default: return nil
        }
        let clamped = points.map(Self.clamped)
        guard Self.isConvex(clamped) else { return nil }
        vertices = clamped
    }

    private init(shape: SubjectShape, vertices: [CGPoint]) {
        self.shape = shape
        self.vertices = vertices
    }

    var bounds: CGRect {
        guard let minX = vertices.map(\.x).min(), let maxX = vertices.map(\.x).max(),
              let minY = vertices.map(\.y).min(), let maxY = vertices.map(\.y).max() else { return .zero }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    var trackingOutline: [CGPoint]? { shape == .rectangle ? nil : vertices }

    func fitted(to target: CGRect) -> SubjectSelection {
        let source = bounds
        guard !source.isEmpty, !target.isEmpty else { return self }
        return SubjectSelection(shape: shape, vertices: vertices.map {
            CGPoint(x: target.minX + ($0.x - source.minX) / source.width * target.width,
                    y: target.minY + ($0.y - source.minY) / source.height * target.height)
        })
    }

    func movingVertex(_ index: Int, by delta: CGPoint) -> SubjectSelection {
        guard shape.editsVertices, vertices.indices.contains(index) else { return self }
        var next = vertices
        next[index] = Self.clamped(CGPoint(x: next[index].x + delta.x, y: next[index].y + delta.y))
        guard Self.isConvex(next) else { return self }
        return SubjectSelection(shape: shape, vertices: next)
    }

    func contains(_ point: CGPoint) -> Bool {
        let products = vertices.indices.map { Self.cross(vertices[$0], vertices[($0 + 1) % vertices.count], point) }
        return !products.isEmpty && (products.allSatisfy { $0 >= 0 } || products.allSatisfy { $0 <= 0 })
    }

    private static func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(1, max(0, point.x)), y: min(1, max(0, point.y)))
    }

    private static func isConvex(_ vertices: [CGPoint]) -> Bool {
        let count = vertices.count
        let products = vertices.indices.map { cross(vertices[$0], vertices[($0 + 1) % count], vertices[($0 + 2) % count]) }
        return products.allSatisfy { $0 > 0.0000001 } || products.allSatisfy { $0 < -0.0000001 }
    }

    private static func cross(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> CGFloat {
        (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
    }
}
