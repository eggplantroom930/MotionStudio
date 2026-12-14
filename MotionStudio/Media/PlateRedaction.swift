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
        try candidates(in: image, orientation: orientation).map(\.bounds)
    }

    static func candidates(in image: CIImage, orientation: CGImagePropertyOrientation = .up) throws -> [PrivacyDetection] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let languages = try request.supportedRecognitionLanguages()
        request.recognitionLanguages = ["ko-KR", "en-US"].filter { languages.contains($0) }
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(ciImage: image, orientation: orientation).perform([request])

        return (request.results ?? []).compactMap { observation in
            guard let reading = observation.topCandidates(3).first(where: { matches($0.string) }) else { return nil }
            let bounds = observation.boundingBox
            return PrivacyDetection(bounds: CGRect(x: bounds.minX, y: 1 - bounds.maxY, width: bounds.width, height: bounds.height),
                                    confidence: reading.confidence)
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

extension PlateRedaction {
    /// Apply privacy before the shared camera, crop, and resize transforms.
    /// Source raster size is used to keep pixel effects consistent across preview scales.
    static func render(_ image: CIImage, regions: [CGRect], cover: PlateCover,
                       layers: [PrivacyLayer], sourceSize: CGSize) -> CIImage {
        let legacy = render(image, regions: regions, cover: cover)
        return layers.reduce(legacy) { output, layer in
            guard layer.effect.enabled else { return output }
            return composite(layer, using: output, over: output, sourceSize: sourceSize)
        }
    }

    private static func composite(_ layer: PrivacyLayer, using source: CIImage,
                                  over output: CIImage, sourceSize: CGSize) -> CIImage {
        let extent = source.extent
        let scale = min(extent.width / max(1, sourceSize.width), extent.height / max(1, sourceSize.height))
        let style = layer.effect
        let path = layer.shape.path {
            CGPoint(x: extent.minX + $0.x * extent.width, y: extent.maxY - $0.y * extent.height)
        }
        let box = path.boundingBoxOfPath
        let feather = max(0, style.feather) * scale
        let padding = style.padding * scale
        let area = box.insetBy(dx: -max(0, padding) - feather * 3 - 2, dy: -max(0, padding) - feather * 3 - 2)
            .integral.intersection(extent)
        guard !area.isEmpty || layer.inverted else { return output }
        let alpha: CIImage
        if let stencil = raster(path: path, in: area, padding: padding, feather: feather, opacity: layer.inverted ? 1 : style.opacity) {
            let onBlack = stencil.composited(over: CIImage(color: .black).cropped(to: extent))
            if layer.inverted {
                alpha = onBlack.applyingFilter("CIColorInvert")
                    .applyingFilter("CIColorMatrix", parameters: [
                        "inputRVector": CIVector(x: style.opacity, y: 0, z: 0, w: 0),
                        "inputGVector": CIVector(x: 0, y: style.opacity, z: 0, w: 0),
                        "inputBVector": CIVector(x: 0, y: 0, z: style.opacity, w: 0),
                    ])
            } else { alpha = onBlack }
        } else {
            // Allocation failure must not silently produce unredacted pixels.
            let black = CIImage(color: .black).cropped(to: layer.inverted ? extent : area)
            return black.composited(over: output).cropped(to: extent)
        }

        let strength = min(1, max(0, style.strength / 100))
        let effect: CIImage
        switch style.style {
        case .solid:
            effect = CIImage(color: CIColor(red: style.red, green: style.green, blue: style.blue))
        case .image:
            let black = CIImage(color: .black).cropped(to: extent)
            if let data = style.artwork, let artwork = CIImage(data: data), !artwork.extent.isEmpty {
                let scale = min(box.width / artwork.extent.width, box.height / artwork.extent.height)
                let sized = artwork.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                effect = sized.transformed(by: CGAffineTransform(translationX: box.midX - sized.extent.midX,
                                                                  y: box.midY - sized.extent.midY)).composited(over: black)
            } else { effect = black }
        case .surrounding:
            // Only sample the surround. Averaging the plate itself can produce flicker.
            let band = CGRect(x: box.minX, y: box.maxY + max(1, padding), width: box.width, height: max(2, box.height / 2))
                .intersection(extent)
            effect = band.isEmpty ? CIImage(color: .black) : source.applyingFilter("CIAreaAverage", parameters: [
                kCIInputExtentKey: CIVector(cgRect: band)
            ]).clampedToExtent()
        case .gaussian, .box:
            let filter = style.style == .gaussian ? "CIGaussianBlur" : "CIBoxBlur"
            let radius = max(1, min(box.width, box.height) * strength / 2)
            effect = source.clampedToExtent().applyingFilter(filter, parameters: [kCIInputRadiusKey: radius])
        case .mosaic:
            let width = max(1, (style.automaticBlocks ? max(box.width / 3, box.height / 1.5) : style.blockWidth * scale) * strength)
            let height = style.automaticBlocks || style.lockBlockRatio ? width : max(1, style.blockHeight * scale * strength)
            let ratio = min(32, max(0.03125, width / height))
            let stretch = CGAffineTransform(scaleX: 1, y: ratio)
            // Anchor the grid to the source, not a noisy per-frame mask center.
            effect = source.transformed(by: stretch).clampedToExtent().applyingFilter("CIPixellate", parameters: [
                kCIInputScaleKey: width,
                kCIInputCenterKey: CIVector(x: extent.minX, y: extent.minY * ratio)
            ]).transformed(by: stretch.inverted())
        }
        return effect.cropped(to: extent).applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: output, kCIInputMaskImageKey: alpha.cropped(to: extent)
        ]).cropped(to: extent)
    }

    private static func raster(path: CGPath, in area: CGRect, padding: CGFloat, feather: CGFloat, opacity: Double) -> CIImage? {
        guard !area.isEmpty, !area.isNull else { return nil }
        // Region-local grayscale buffers have a fixed upper bound even on 8K media.
        let ratio = min(1, 2048 / max(area.width, area.height))
        let width = max(1, Int(ceil(area.width * ratio)))
        let height = max(1, Int(ceil(area.height * ratio)))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let xScale = CGFloat(width) / area.width, yScale = CGFloat(height) / area.height
        context.scaleBy(x: xScale, y: yScale)
        context.translateBy(x: -area.minX, y: -area.minY)
        context.addPath(path)
        context.setFillColor(gray: 1, alpha: 1)
        context.fillPath(using: .evenOdd)
        guard let bitmap = context.makeImage() else { return nil }
        var mask = CIImage(cgImage: bitmap, options: [.colorSpace: NSNull()])
            .transformed(by: CGAffineTransform(scaleX: 1 / xScale, y: 1 / yScale))
            .transformed(by: CGAffineTransform(translationX: area.minX, y: area.minY))
        if abs(padding) >= 0.5 {
            mask = mask.applyingFilter(padding > 0 ? "CIMorphologyMaximum" : "CIMorphologyMinimum",
                                       parameters: [kCIInputRadiusKey: abs(padding)])
        }
        if feather >= 0.5 {
            mask = mask.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: feather])
        }
        if opacity < 1 {
            mask = mask.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: opacity, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: opacity, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: opacity, w: 0),
            ])
        }
        return mask.cropped(to: area)
    }
}
