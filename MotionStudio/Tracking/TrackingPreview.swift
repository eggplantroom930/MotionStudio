import CoreGraphics

struct TrackingPreview {
    struct Frame {
        let region: CGRect
        let translation: CGVector

        func sourceRegion(for visibleRegion: CGRect) -> CGRect {
            visibleRegion.offsetBy(dx: -translation.dx, dy: -translation.dy)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
    }

    let result: TrackingResult
    let geometry: VideoGeometry

    func frame(at index: Int, strength: Double) -> Frame? {
        guard let seed = result.samples.first?.bounds,
              let current = result.sample(at: index)?.bounds else { return nil }

        let anchor = geometry.displayRect(fromSourcePixels: seed.rect)
        let region = geometry.displayRect(fromSourcePixels: current.rect)
        let amount = CGFloat(min(max(strength, 0), 1))
        let translation = CGVector(
            dx: (anchor.midX - region.midX) * amount,
            dy: (anchor.midY - region.midY) * amount
        )
        return Frame(region: region.offsetBy(dx: translation.dx, dy: translation.dy), translation: translation)
    }
}
