import Vision

enum SubjectSuggestion {
    static func suggest(in image: CGImage) async throws -> CGRect? {
        try Task.checkCancellation()
        let request = VNGenerateObjectnessBasedSaliencyImageRequest()
        try VNImageRequestHandler(cgImage: image).perform([request])
        try Task.checkCancellation()
        let candidates = (request.results?.first?.salientObjects ?? []).compactMap { observation -> CGRect? in
            let box = observation.boundingBox.intersection(ViewportTransform.bounds)
            let area = box.width * box.height
            return area >= 0.006 && area <= 0.85 ? box : nil
        }
        guard let best = candidates.max(by: { score($0) < score($1) }) else { return nil }
        let padding = best.insetBy(dx: -best.width * 0.04, dy: -best.height * 0.04)
            .intersection(ViewportTransform.bounds)
        return CGRect(x: padding.minX, y: 1 - padding.maxY, width: padding.width, height: padding.height)
    }

    private static func score(_ box: CGRect) -> CGFloat {
        let distance = hypot(box.midX - 0.5, box.midY - 0.5)
        return sqrt(box.width * box.height) / (1 + distance)
    }
}
