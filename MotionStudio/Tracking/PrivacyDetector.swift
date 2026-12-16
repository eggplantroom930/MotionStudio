import CoreImage
import Vision

struct PrivacyDetection: Equatable {
    let bounds: CGRect
    let confidence: Float

    static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let intersection = a.intersection(b)
        guard !intersection.isEmpty else { return 0 }
        let shared = intersection.width * intersection.height
        return shared / (a.width * a.height + b.width * b.height - shared)
    }
}

struct PrivacyAnalysis: Codable, Equatable {
    var threshold: Float = 0.35
    var overlap: Double = 0.40
    var tiles: Int = 1
    var tileOverlap: Double = 0.22
    var redetectInterval: Double = 0.25
    var minimumTrackingConfidence: Float = 0.35
    var maximumObjects: Int = 24
    var proxyEdge: CGFloat = 1280
    var roi: CGRect? = nil
    var roiOutline: PrivacyShape? = nil
    var refineDetections = false
    var stability: Double = 0.65

    static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)

    func tiles(in roi: CGRect, raster: CGSize) -> [CGRect] {
        let columns = max(1, min(tiles, 4))
        let rows = max(1, Int((Double(columns) * raster.height * roi.height / max(1, raster.width * roi.width)).rounded()))
        let boundedRows = min(4, rows)
        guard columns > 1 || boundedRows > 1 else { return [roi] }
        let cellWidth = roi.width / Double(columns), cellHeight = roi.height / Double(boundedRows)
        let padding = min(0.45, max(0, tileOverlap)) / 2
        var regions = [roi]
        for row in 0..<boundedRows {
            for column in 0..<columns {
                let cell = CGRect(x: roi.minX + cellWidth * Double(column), y: roi.minY + cellHeight * Double(row),
                                  width: cellWidth, height: cellHeight)
                regions.append(cell.insetBy(dx: -cellWidth * padding, dy: -cellHeight * padding).intersection(roi))
            }
        }
        return regions
    }
}

final class PrivacyDetector {
    private let model: PrivacyModel
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let space = CGColorSpace(name: CGColorSpace.sRGB)!
    #if MOTIONSTUDIO_AI
    private var engine: OpaquePointer?
    private var bitmap: [UInt8] = []
    private var tensor: [Float] = []
    #endif

    init(model: PrivacyModel, modelFile: URL? = nil) throws {
        self.model = model
        guard model.supported else { throw PrivacyModelError.noPermission }
        if model.requiresONNX {
            #if MOTIONSTUDIO_AI
            guard let file = modelFile ?? PrivacyModelFiles.installedURL(for: model) else { throw PrivacyModelError.notInstalled }
            try PrivacyModelFiles.verify(file, model: model)
            let family: Int32 = model.backend == .yunet ? 1 : 0
            guard let engine = file.withUnsafeFileSystemRepresentation({
                ms_privacy_open($0, Int32(model.edge), family)
            }) else { throw PrivacyModelError.incompatible }
            self.engine = engine
            bitmap = Array(repeating: 0, count: model.edge * model.edge * 4)
            tensor = Array(repeating: 0, count: model.edge * model.edge * 3)
            #endif
        }
    }

    deinit {
        #if MOTIONSTUDIO_AI
        if let engine { ms_privacy_close(engine) }
        #endif
    }

    func detect(in image: CIImage, settings: PrivacyAnalysis) throws -> [PrivacyDetection] {
        let extent = image.extent
        guard extent.width.isFinite, extent.height.isFinite, extent.width > 1, extent.height > 1 else {
            throw MediaError.unreadable
        }
        let roi = (settings.roi ?? PrivacyAnalysis.unit).intersection(PrivacyAnalysis.unit)
        guard !roi.isEmpty else { return [] }
        let tiles = settings.tiles(in: roi, raster: extent.size)
        var found: [PrivacyDetection] = []
        for tile in tiles {
            try Task.checkCancellation()
            found += try detect(in: image, tile: tile, threshold: settings.threshold)
        }
        if settings.refineDetections {
            let regions = Self.merge(found, overlap: settings.overlap, limit: min(8, settings.maximumObjects))
            for detection in regions {
                try Task.checkCancellation()
                let bounds = detection.bounds
                let crop = bounds.insetBy(dx: -bounds.width * 0.65, dy: -bounds.height * 0.65).intersection(roi)
                found += try detect(in: image, tile: crop, threshold: settings.threshold)
            }
        }
        if let outline = settings.roiOutline {
            let path = outline.path { $0 }
            found.removeAll { !path.contains(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY), using: .evenOdd) }
        }
        return Self.merge(found, overlap: settings.overlap, limit: settings.maximumObjects)
    }

    static func merge(_ candidates: [PrivacyDetection], overlap: Double, limit: Int) -> [PrivacyDetection] {
        var accepted: [PrivacyDetection] = []
        let threshold = min(0.95, max(0.05, overlap))
        for item in candidates.sorted(by: { $0.confidence > $1.confidence }) {
            if let index = accepted.firstIndex(where: { PrivacyDetection.overlap($0.bounds, item.bounds) >= threshold }) {
                // Keep the union so tile-edge clipping cannot uncover part of an object.
                let previous = accepted[index]
                accepted[index] = PrivacyDetection(bounds: previous.bounds.union(item.bounds), confidence: previous.confidence)
            } else if accepted.count < max(1, limit) {
                accepted.append(item)
            }
        }
        return accepted
    }

    private func detect(in image: CIImage, tile: CGRect, threshold: Float) throws -> [PrivacyDetection] {
        let extent = image.extent
        let crop = CGRect(x: extent.minX + tile.minX * extent.width, y: extent.maxY - tile.maxY * extent.height,
                          width: extent.width * tile.width, height: extent.height * tile.height)
        guard crop.width >= 2, crop.height >= 2 else { return [] }
        let patch = image.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
        let results: [PrivacyDetection]
        switch model.backend {
        case .ocr, .visionFace:
            // Bound the Vision input independently of the imported image dimensions.
            let ratio = min(1, 1920 / max(crop.width, crop.height))
            let small = patch.transformed(by: CGAffineTransform(scaleX: ratio, y: ratio))
            if model.backend == .ocr {
                results = try PlateDetector.candidates(in: small).filter { $0.confidence >= threshold }
            } else {
                let request = VNDetectFaceRectanglesRequest()
                try VNImageRequestHandler(ciImage: small).perform([request])
                results = (request.results ?? []).compactMap {
                    let rect = $0.boundingBox
                    guard $0.confidence >= threshold else { return nil }
                    return PrivacyDetection(bounds: CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height),
                                            confidence: $0.confidence)
                }
            }
        case .yolo, .yunet:
            #if MOTIONSTUDIO_AI
            results = try predict(patch, threshold: threshold)
            #else
            throw PrivacyModelError.noPermission
            #endif
        }
        return results.compactMap { result in
            let box = CGRect(x: tile.minX + result.bounds.minX * tile.width, y: tile.minY + result.bounds.minY * tile.height,
                             width: result.bounds.width * tile.width, height: result.bounds.height * tile.height)
                .intersection(tile)
            guard !box.isEmpty else { return nil }
            return PrivacyDetection(bounds: box, confidence: result.confidence)
        }
    }

    #if MOTIONSTUDIO_AI
    private func predict(_ patch: CIImage, threshold: Float) throws -> [PrivacyDetection] {
        guard let engine else { throw PrivacyModelError.notInstalled }
        let edge = model.edge
        let dimension = CGFloat(edge)
        let size = patch.extent.size
        let ratio = dimension / max(size.width, size.height)
        let width = max(1, (size.width * ratio).rounded(.toNearestOrEven))
        let height = max(1, (size.height * ratio).rounded(.toNearestOrEven))
        let left = floor((dimension - width) / 2)
        let top = floor((dimension - height) / 2)
        let scaled = patch.transformed(by: CGAffineTransform(scaleX: width / size.width, y: height / size.height))
        guard let raster = context.createCGImage(scaled, from: CGRect(x: 0, y: 0, width: width, height: height),
                                                 format: .RGBA8, colorSpace: space) else { throw MediaError.unreadable }
        let isYolo = model.backend == .yolo
        let wrote = bitmap.withUnsafeMutableBytes { bytes -> Bool in
            let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            guard let rasterizer = CGContext(data: bytes.baseAddress, width: edge, height: edge, bitsPerComponent: 8,
                                              bytesPerRow: 4 * edge, space: space, bitmapInfo: format) else { return false }
            let gray: CGFloat = isYolo ? 114 / 255 : 0
            rasterizer.setFillColor(red: gray, green: gray, blue: gray, alpha: 1)
            rasterizer.fill(CGRect(x: 0, y: 0, width: edge, height: edge))
            rasterizer.interpolationQuality = .none
            rasterizer.draw(raster, in: CGRect(x: left, y: dimension - top - height, width: width, height: height))
            return true
        }
        guard wrote else { throw MediaError.analysisBufferUnavailable }
        let plane = edge * edge
        let factor: Float = isYolo ? 1 / 255 : 1
        for pixel in 0..<plane {
            let offset = pixel * 4
            tensor[pixel] = Float(bitmap[offset + (isYolo ? 0 : 2)]) * factor
            tensor[plane + pixel] = Float(bitmap[offset + 1]) * factor
            tensor[2 * plane + pixel] = Float(bitmap[offset + (isYolo ? 2 : 0)]) * factor
        }

        var boxes = [MSPrivacyDetection](repeating: MSPrivacyDetection(), count: 512)
        let count = tensor.withUnsafeMutableBufferPointer { data in
            boxes.withUnsafeMutableBufferPointer {
                ms_privacy_run(engine, data.baseAddress, threshold, $0.baseAddress, $0.count)
            }
        }
        guard count >= 0 else { throw PrivacyModelError.incompatible }
        return boxes.prefix(Int(count)).compactMap { box in
            let bounds = CGRect(x: (CGFloat(box.x1) - left) / width, y: (CGFloat(box.y1) - top) / height,
                                width: CGFloat(box.x2 - box.x1) / width, height: CGFloat(box.y2 - box.y1) / height)
                .intersection(PrivacyAnalysis.unit)
            guard !bounds.isEmpty else { return nil }
            return PrivacyDetection(bounds: bounds, confidence: box.score)
        }
    }
    #endif
}
