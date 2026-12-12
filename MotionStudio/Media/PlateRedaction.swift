import CoreImage
import CoreGraphics
import Vision

enum PlateCover: String, CaseIterable, Codable, Identifiable {
    case mosaic, matchingColor

    var id: Self { self }
    var title: String { self == .mosaic ? "모자이크" : "주변색" }
}

enum PlateDetector {
    // Number plates with two or three digits, one Hangul syllable and four digits.
    private static let koreanPlate = try! NSRegularExpression(pattern: #"(?<![0-9])[0-9]{2,3}[가-힣][0-9]{4}(?![0-9])"#)

    static func matches(_ text: String) -> Bool {
        let compact = text.filter { !$0.isWhitespace && $0 != "-" && $0 != "·" }
        return koreanPlate.firstMatch(in: compact, range: NSRange(compact.startIndex..., in: compact)) != nil
    }

    static func detect(in image: CIImage, orientation: CGImagePropertyOrientation = .up) throws -> [CGRect] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let languages = try request.supportedRecognitionLanguages()
        request.recognitionLanguages = ["ko-KR", "en-US"].filter { languages.contains($0) }
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(ciImage: image, orientation: orientation).perform([request])

        return (request.results ?? []).compactMap { observation in
            guard observation.topCandidates(3).contains(where: { matches($0.string) }) else { return nil }
            let bounds = observation.boundingBox
            return CGRect(x: bounds.minX, y: 1 - bounds.maxY, width: bounds.width, height: bounds.height)
        }
    }
}

enum PlateRedaction {
    /// Regions are normalized in the oriented image, measured from its top-left.
    static func render(_ image: CIImage, regions: [CGRect], cover: PlateCover) -> CIImage {
        let extent = image.extent
        return regions.reduce(image) { output, region in
            let padded = region.insetBy(dx: -region.width * 0.21, dy: -region.height * 0.38)
            let rect = CGRect(
                x: extent.minX + padded.minX * extent.width,
                y: extent.minY + (1 - padded.maxY) * extent.height,
                width: padded.width * extent.width, height: padded.height * extent.height
            ).intersection(extent)
            guard !rect.isEmpty else { return output }

            let mask: CIImage
            switch cover {
            case .mosaic:
                // Few blocks across the text make individual digits unreadable.
                mask = image.clampedToExtent().applyingFilter("CIPixellate", parameters: [
                    kCIInputScaleKey: max(8, ceil(max(rect.width / 3, rect.height / 1.5))),
                    kCIInputCenterKey: CIVector(x: rect.midX, y: rect.midY)
                ])
            case .matchingColor:
                let surroundings = rect.insetBy(dx: -rect.width * 0.6, dy: -rect.height * 0.7).intersection(extent)
                mask = image.applyingFilter("CIAreaAverage", parameters: [
                    kCIInputExtentKey: CIVector(cgRect: surroundings)
                ]).clampedToExtent()
            }
            let opaque = mask.cropped(to: rect)
                .composited(over: CIImage(color: .black).cropped(to: rect))
                .cropped(to: rect)
            return opaque.composited(over: output).cropped(to: extent)
        }
    }
}
