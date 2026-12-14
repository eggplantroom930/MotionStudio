import CoreImage
import CoreVideo
import Vision

/// A Vision contour is an editable polygon for a still frame. Video movement
/// is handled separately by the selected mask tracker.
enum PrivacySegmentation {
    static func foreground(in image: CIImage, around selection: PrivacyShape) throws -> PrivacyShape? {
        let extent = image.extent
        let box = selection.bounds
        let padded = box.insetBy(dx: -box.width * 0.45, dy: -box.height * 0.45).intersection(PrivacyAnalysis.unit)
        guard !padded.isEmpty else { return nil }
        let roi = CGRect(x: extent.minX + padded.minX * extent.width, y: extent.maxY - padded.maxY * extent.height,
                         width: padded.width * extent.width, height: padded.height * extent.height)
        let scale = min(1, 1280 / max(roi.width, roi.height))
        let source = image.cropped(to: roi)
            .transformed(by: CGAffineTransform(translationX: -roi.minX, y: -roi.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let handler = VNImageRequestHandler(ciImage: source)
        let instances = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([instances])
        guard let result = instances.results?.first, !result.allInstances.isEmpty else { return nil }
        let center = CGPoint(x: (box.midX - padded.minX) / padded.width, y: (box.midY - padded.minY) / padded.height)
        let labels = result.instanceMask
        guard CVPixelBufferGetPixelFormatType(labels) == kCVPixelFormatType_OneComponent8,
              CVPixelBufferLockBaseAddress(labels, .readOnly) == kCVReturnSuccess else { return nil }
        let label = instance(at: center, labels: labels, candidates: result.allInstances)
        CVPixelBufferUnlockBaseAddress(labels, .readOnly)
        guard let label else { return nil }
        let mask = try result.generateScaledMaskForImage(forInstances: IndexSet(integer: label), from: handler)
        try Task.checkCancellation()
        let contours = VNDetectContoursRequest()
        contours.detectsDarkOnLight = false
        contours.maximumImageDimension = 640
        try VNImageRequestHandler(cvPixelBuffer: mask).perform([contours])
        guard let observation = contours.results?.first,
              let contour = observation.topLevelContours.first(where: {
                  $0.normalizedPath.contains(CGPoint(x: center.x, y: 1 - center.y))
              }) ?? observation.topLevelContours.max(by: { area($0) < area($1) }) else { return nil }
        let polygon = try contour.polygonApproximation(epsilon: 0.005)
        let points = polygon.normalizedPoints
        let strideLength = max(1, Int(ceil(Double(points.count) / 128)))
        var outline = PrivacyShape(.zero, form: .polygon)
        outline.vertices = stride(from: 0, to: points.count, by: strideLength).map { index in
            let point = points[index]
            return CGPoint(x: padded.minX + CGFloat(point.x) * padded.width, y: padded.minY + (1 - CGFloat(point.y)) * padded.height)
        }
        return outline.isDrawable ? outline : nil
    }

    private static func area(_ contour: VNContour) -> CGFloat {
        let bounds = contour.normalizedPath.boundingBoxOfPath
        return bounds.width * bounds.height
    }

    private static func instance(at center: CGPoint, labels: CVPixelBuffer, candidates: IndexSet) -> Int? {
        guard let base = CVPixelBufferGetBaseAddress(labels)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let width = CVPixelBufferGetWidth(labels), height = CVPixelBufferGetHeight(labels)
        guard width > 0, height > 0 else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(labels)
        // A small local vote tolerates a center landing in a hole or on a boundary.
        var hits: [Int: Int] = [:]
        for y in -2...2 {
            for x in -2...2 {
                let row = max(0, min(height - 1, Int(center.y * CGFloat(height)) + y))
                let column = max(0, min(width - 1, Int(center.x * CGFloat(width)) + x))
                let label = Int(base[row * rowBytes + column])
                if candidates.contains(label) { hits[label, default: 0] += 1 }
            }
        }
        return hits.max { $0.value < $1.value }?.key
    }

    static func foreground(in clip: VideoClip, frame: Int, around selection: PrivacyShape) async throws -> PrivacyShape? {
        let time = clip.frames.timestamps[frame]
        let reader = try VideoDecoder(asset: clip.asset, track: clip.track, start: time)
        while let sample = try reader.next() {
            try Task.checkCancellation()
            if sample.pts == time {
                return try foreground(in: CIImage(cvPixelBuffer: sample.pixels).oriented(clip.geometry.exifOrientation), around: selection)
            }
            if sample.pts > time { break }
        }
        throw MediaError.frameUnavailable
    }
}
