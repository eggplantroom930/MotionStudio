import CoreImage
import CoreVideo

/// Produces transient, 8-bit analysis frames in the original raster orientation.
final class AnalysisProxy {
    private let sourceSize: CGSize
    private let size: CGSize
    /// Content bounds in top-left raster coordinates, excluding any padding.
    let contentRect: CGRect
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private let pool: CVPixelBufferPool

    init(sourceSize: CGSize, longestEdge: CGFloat = 960, rasterSize: CGSize? = nil, preservesAspect: Bool = false) throws {
        self.sourceSize = sourceSize
        let ratio = min(1, longestEdge / max(sourceSize.width, sourceSize.height))
        let width = max(1, Int((rasterSize?.width ?? (sourceSize.width * ratio)).rounded()))
        let height = max(1, Int((rasterSize?.height ?? (sourceSize.height * ratio)).rounded()))
        let fullSize = CGSize(width: width, height: height)
        size = fullSize
        if preservesAspect {
            let scale = min(fullSize.width / sourceSize.width, fullSize.height / sourceSize.height)
            let contentWidth = min(fullSize.width, max(1, (sourceSize.width * scale).rounded()))
            let contentHeight = min(fullSize.height, max(1, (sourceSize.height * scale).rounded()))
            contentRect = CGRect(x: ((fullSize.width - contentWidth) / 2).rounded(.down),
                                 y: ((fullSize.height - contentHeight) / 2).rounded(.down),
                                 width: contentWidth, height: contentHeight)
        } else {
            contentRect = CGRect(origin: .zero, size: fullSize)
        }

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

        let extent = CGRect(origin: .zero, size: size)
        let transform = CGAffineTransform(a: contentRect.width / sourceSize.width, b: 0, c: 0,
                                          d: contentRect.height / sourceSize.height,
                                          tx: contentRect.minX, ty: size.height - contentRect.maxY)
        var image = CIImage(cvPixelBuffer: original).transformed(by: transform)
        if contentRect != extent {
            image = image.composited(over: CIImage(color: .black).cropped(to: extent))
        }
        context.render(image, to: proxy, bounds: extent, colorSpace: colorSpace)
        return proxy
    }
}
