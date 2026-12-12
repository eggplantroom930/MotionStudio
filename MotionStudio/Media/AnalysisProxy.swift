import CoreImage
import CoreVideo

/// Produces transient, 8-bit analysis frames in the original raster orientation.
final class AnalysisProxy {
    private let sourceSize: CGSize
    private let size: CGSize
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private let pool: CVPixelBufferPool

    init(sourceSize: CGSize, longestEdge: CGFloat = 960, rasterSize: CGSize? = nil) throws {
        self.sourceSize = sourceSize
        let ratio = min(1, longestEdge / max(sourceSize.width, sourceSize.height))
        let width = max(1, Int((rasterSize?.width ?? (sourceSize.width * ratio)).rounded()))
        let height = max(1, Int((rasterSize?.height ?? (sourceSize.height * ratio)).rounded()))
        size = CGSize(width: width, height: height)

        var created: CVPixelBufferPool?
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ]
        let status = CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &created)
        guard status == kCVReturnSuccess, let created else { throw MediaError.analysisBufferUnavailable }
        pool = created
    }

    func makeFrame(from original: CVPixelBuffer) throws -> CVPixelBuffer {
        let width = CVPixelBufferGetWidth(original)
        let height = CVPixelBufferGetHeight(original)
        guard CGSize(width: width, height: height) == sourceSize else {
            throw MediaError.unsupportedGeometry
        }

        let allocation = [kCVPixelBufferPoolAllocationThresholdKey as String: 3] as CFDictionary
        var proxy: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, allocation, &proxy)
        guard status == kCVReturnSuccess, let proxy else { throw MediaError.analysisBufferUnavailable }

        let image = CIImage(cvPixelBuffer: original).transformed(by: CGAffineTransform(
            scaleX: size.width / sourceSize.width,
            y: size.height / sourceSize.height
        ))
        context.render(image, to: proxy, bounds: CGRect(origin: .zero, size: size), colorSpace: colorSpace)
        return proxy
    }
}
