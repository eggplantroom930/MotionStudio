import CoreGraphics
import ImageIO

// Editor rectangles have a top-left origin in the oriented preview.
// Vision rectangles have a bottom-left origin in the encoded raster.
struct VideoGeometry {
    let encodedSize: CGSize
    let displaySize: CGSize
    private let encodedToDisplay: CGAffineTransform

    init(encodedSize: CGSize, preferredTransform: CGAffineTransform) throws {
        let axes = [preferredTransform.a, preferredTransform.b, preferredTransform.c, preferredTransform.d]
        let isAxisAligned = axes.allSatisfy { $0 == -1 || $0 == 0 || $0 == 1 }
            && abs(preferredTransform.a * preferredTransform.d - preferredTransform.b * preferredTransform.c) == 1
            && (preferredTransform.a == 0) != (preferredTransform.b == 0)
            && (preferredTransform.c == 0) != (preferredTransform.d == 0)

        guard encodedSize.width.isFinite, encodedSize.height.isFinite,
              encodedSize.width > 0, encodedSize.height > 0, isAxisAligned,
              preferredTransform.tx.isFinite, preferredTransform.ty.isFinite else {
            throw MediaError.unsupportedGeometry
        }

        let orientedBounds = CGRect(origin: .zero, size: encodedSize).applying(preferredTransform)
        self.encodedSize = encodedSize
        displaySize = orientedBounds.size
        encodedToDisplay = preferredTransform.concatenating(
            CGAffineTransform(translationX: -orientedBounds.minX, y: -orientedBounds.minY)
        )
    }

    func visionRect(fromDisplayRect rect: CGRect) -> CGRect {
        let encoded = rect.applying(scale(to: displaySize)).applying(encodedToDisplay.inverted())
        let normalized = encoded.applying(scale(from: encodedSize))
        return flipVertically(normalized).intersection(unitRect)
    }

    func sourcePixels(fromVisionRect rect: CGRect) -> CGRect {
        flipVertically(rect).applying(scale(to: encodedSize))
    }

    func displayRect(fromSourcePixels rect: CGRect) -> CGRect {
        rect.applying(encodedToDisplay).applying(scale(from: displaySize))
    }

    func encodedPoint(fromDisplay point: CGPoint) -> CGPoint {
        point.applying(scale(to: displaySize)).applying(encodedToDisplay.inverted()).applying(scale(from: encodedSize))
    }

    func displayPoint(fromSourcePixels point: PixelPoint) -> CGPoint {
        CGPoint(x: point.x, y: point.y).applying(encodedToDisplay).applying(scale(from: displaySize))
    }

    func displayCornerOrder() -> [Int] {
        let origin = [CGPoint.zero, CGPoint(x: encodedSize.width, y: 0),
                      CGPoint(x: encodedSize.width, y: encodedSize.height), CGPoint(x: 0, y: encodedSize.height)]
        let displayed = origin.map { $0.applying(encodedToDisplay) }
        let ordered = [CGPoint.zero, CGPoint(x: displaySize.width, y: 0),
                       CGPoint(x: displaySize.width, y: displaySize.height), CGPoint(x: 0, y: displaySize.height)]
        return ordered.compactMap { displayed.firstIndex(of: $0) }
    }

    var exifOrientation: CGImagePropertyOrientation {
        if encodedToDisplay.a == 1 { return encodedToDisplay.d == 1 ? .up : .downMirrored }
        if encodedToDisplay.a == -1 { return encodedToDisplay.d == -1 ? .down : .upMirrored }
        if encodedToDisplay.b == 1 { return encodedToDisplay.c == -1 ? .right : .leftMirrored }
        return encodedToDisplay.c == 1 ? .left : .rightMirrored
    }

    private var unitRect: CGRect { CGRect(x: 0, y: 0, width: 1, height: 1) }

    private func flipVertically(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
    }

    private func scale(to size: CGSize) -> CGAffineTransform {
        CGAffineTransform(scaleX: size.width, y: size.height)
    }

    private func scale(from size: CGSize) -> CGAffineTransform {
        CGAffineTransform(scaleX: 1 / size.width, y: 1 / size.height)
    }
}
