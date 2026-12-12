import SwiftUI

/// Uses the same nearest-edge extension as the video compositor for a paused frame.
struct FrameViewportView: View {
    let image: CGImage
    let transform: ViewportTransform
    let edges: StabilizationEdges

    private struct Band {
        let screen: Range<CGFloat>
        let pixels: Range<Int>
    }

    var body: some View {
        Canvas { context, size in
            let extent = CGRect(origin: .zero, size: size)
            let normalized = transform.visibleRegion(for: ViewportTransform.bounds)
            let frame = normalized.applying(CGAffineTransform(scaleX: size.width, y: size.height))
            context.fill(Path(extent), with: .color(.black))
            if edges == .fill && !frame.contains(extent) {
                let columns = bands(frame.minX..<frame.maxX, canvas: size.width, pixels: image.width)
                let rows = bands(frame.minY..<frame.maxY, canvas: size.height, pixels: image.height)
                for row in rows {
                    for column in columns {
                        let target = CGRect(x: column.screen.lowerBound, y: row.screen.lowerBound,
                                            width: column.screen.upperBound - column.screen.lowerBound,
                                            height: row.screen.upperBound - row.screen.lowerBound)
                        let crop = CGRect(x: column.pixels.lowerBound, y: row.pixels.lowerBound,
                                          width: column.pixels.count, height: row.pixels.count)
                        if let slice = image.cropping(to: crop) {
                            context.draw(Image(decorative: slice, scale: 1), in: target)
                        }
                    }
                }
            } else {
                context.draw(Image(decorative: image, scale: 1), in: frame)
            }
        }
        .accessibilityLabel("영상 프레임")
    }

    private func bands(_ frame: Range<CGFloat>, canvas: CGFloat, pixels: Int) -> [Band] {
        var result: [Band] = []
        if frame.lowerBound > 0 { result.append(Band(screen: 0..<frame.lowerBound, pixels: 0..<1)) }
        if frame.upperBound > 0 && frame.lowerBound < canvas {
            result.append(Band(screen: frame, pixels: 0..<pixels))
        }
        if frame.upperBound < canvas {
            result.append(Band(screen: frame.upperBound..<canvas, pixels: (pixels - 1)..<pixels))
        }
        return result
    }
}
