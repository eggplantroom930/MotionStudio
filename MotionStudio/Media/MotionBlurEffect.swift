import CoreImage
import CoreImage.CIFilterBuiltins
import CoreMedia

struct MotionBlurSettings: Codable, Equatable {
    enum Quality: String, Codable, CaseIterable, Identifiable {
        case directional, shutter
        var id: Self { self }
        var title: String { self == .directional ? "가벼움 · 방향 블러" : "고품질 · 셔터 샘플" }
    }

    var strength = 0.0
    var quality = Quality.shutter
    var enabled: Bool { strength.isFinite && strength > 0 }
}

struct MotionBlurEffect {
    let settings: MotionBlurSettings
    let tracking: TrackingPreview?
    let camera: CameraStabilization?

    func apply(to image: CIImage, at time: CMTime, spacing: Double) -> CIImage {
        guard settings.enabled, time.isNumeric, spacing.isFinite, spacing > 0 else { return image }
        let interval = CMTime(seconds: min(0.1, spacing) * 0.5 * min(1, settings.strength), preferredTimescale: 60_000)
        guard interval > .zero else { return image }
        let start = CMTimeSubtract(time, interval)
        let end = CMTimeAdd(time, interval)
        func displacement(_ from: CMTime, _ to: CMTime) -> CGVector? {
            tracking?.measuredDisplacement(from: from, to: to) ?? camera?.measuredDisplacement(from: from, to: to)
        }

        let extent = image.extent
        if settings.quality == .directional {
            guard let motion = displacement(start, end) else { return image }
            let x = motion.dx * extent.width, y = -motion.dy * extent.height
            let radius = min(42, hypot(x, y) / 2)
            guard radius > 0.35 else { return image }
            let filter = CIFilter.motionBlur()
            filter.inputImage = image.clampedToExtent()
            filter.radius = Float(radius)
            filter.angle = Float(atan2(y, x))
            return filter.outputImage?.cropped(to: extent) ?? image
        }

        // Integrate several points along the measured path. Use one sample per pixel until
        // the footprint reaches nine taps, and limit the radius to keep playback bounded.
        guard let before = displacement(start, time), let after = displacement(time, end) else { return image }
        let left = CGPoint(x: -before.dx * extent.width, y: before.dy * extent.height)
        let right = CGPoint(x: after.dx * extent.width, y: -after.dy * extent.height)
        let distance = hypot(left.x, left.y) + hypot(right.x, right.y)
        guard distance > 0.7 else { return image }
        let span = min(1, 64 / distance)
        let halfTaps = max(1, Int(min(4, ceil(distance * span / 4))))
        let clamped = image.clampedToExtent()
        var accumulated = image
        var count = 1
        for index in 1...halfTaps {
            let fraction = span * CGFloat(index) / CGFloat(halfTaps)
            for offset in [left, right] {
                let sample = clamped.transformed(by: CGAffineTransform(translationX: offset.x * fraction, y: offset.y * fraction))
                count += 1
                let matrix = CIFilter.colorMatrix()
                matrix.inputImage = sample.cropped(to: extent)
                matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1 / CGFloat(count))
                if let next = matrix.outputImage { accumulated = next.composited(over: accumulated) }
            }
        }
        return accumulated.cropped(to: extent)
    }

    static func spacing(at index: Int, in timestamps: [CMTime]) -> Double {
        guard timestamps.count > 1, timestamps.indices.contains(index) else { return 0 }
        let first = max(0, index - 1), last = min(timestamps.count - 1, index + 1)
        return CMTimeSubtract(timestamps[last], timestamps[first]).seconds / Double(last - first)
    }
}
