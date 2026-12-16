#if MOTIONSTUDIO_OPENCV
import CoreGraphics
import CoreVideo
#if canImport(OpenCVTrackingBridge)
import OpenCVTrackingBridge
#endif

final class OpenCVFrameTracker: FrameTracking {
    private let tracker: OpaquePointer
    private let geometry: VideoGeometry
    private let polygonSize: Int

    init(mode: TrackingMode, region: CGRect, geometry: VideoGeometry, encodedOutline: [CGPoint]?) throws {
        let nativeMode: Int32
        switch mode {
        case .opticalFlowFast: nativeMode = 0
        case .opticalFlowAccurate: nativeMode = 1
        case .opticalFlowPlanar: nativeMode = 2
        case .opticalFlowSpatial, .opticalFlowXFeat: nativeMode = 3
        case .vision: throw TrackingBackendError.unavailable
        }
        guard let tracker = ms_cv_tracker_create(nativeMode, region.minX, 1 - region.maxY, region.width, region.height) else {
            throw TrackingBackendError.processingFailed
        }
        if mode == .opticalFlowXFeat {
            guard let url = TrackingMode.xfeatURL,
                  url.withUnsafeFileSystemRepresentation({ ms_cv_tracker_set_xfeat_model(tracker, $0) }) == 1 else {
                ms_cv_tracker_destroy(tracker)
                throw TrackingBackendError.unavailable
            }
        }
        if let encodedOutline {
            let polygon = encodedOutline.map { MSOpenCVPoint(x: $0.x, y: $0.y) }
            let accepted = polygon.withUnsafeBufferPointer { buffer in
                ms_cv_tracker_set_mask(tracker, buffer.baseAddress, buffer.count)
            }
            guard accepted == 1 else {
                ms_cv_tracker_destroy(tracker)
                throw MediaError.unsupportedGeometry
            }
        }
        self.tracker = tracker
        self.geometry = geometry
        polygonSize = encodedOutline?.count ?? 0
    }

    deinit { ms_cv_tracker_destroy(tracker) }

    func observe(_ frame: CVPixelBuffer, seed: Bool) throws -> FrameObservation {
        let width = CVPixelBufferGetWidth(frame)
        let height = CVPixelBufferGetHeight(frame)
        var result = MSOpenCVObservation()
        let status = ms_cv_tracker_step_pixel_buffer(tracker, frame, &result)
        guard status >= 0 else { throw TrackingBackendError.processingFailed }
        guard status == 1, !seed else { return FrameObservation(bounds: nil, confidence: nil) }

        let bounds = CGRect(x: result.x, y: 1 - result.y - result.height, width: result.width, height: result.height)
        let source = geometry.encodedSize
        let corners = [result.top_left, result.top_right, result.bottom_right, result.bottom_left].map {
            PixelPoint(x: $0.x * source.width, y: $0.y * source.height)
        }
        let error = hypot(result.error_x * source.width / Double(width), result.error_y * source.height / Double(height))
        let motion = TrackingMotion(
            corners: corners, reprojectionErrorPixels: error, inlierCount: Int(result.inliers),
            candidateCount: Int(result.candidates), rotationDegrees: result.rotation_degrees, scale: result.scale,
            reacquired: result.reacquired != 0
        )
        var outline: [PixelPoint]?
        if polygonSize > 0 {
            var polygon = Array(repeating: MSOpenCVPoint(), count: polygonSize)
            let count = polygon.withUnsafeMutableBufferPointer { buffer in
                ms_cv_tracker_copy_mask(tracker, buffer.baseAddress, buffer.count)
            }
            if count == polygonSize {
                outline = polygon.map { PixelPoint(x: $0.x * source.width, y: $0.y * source.height) }
            }
        }
        return FrameObservation(bounds: bounds, confidence: Float(result.confidence), motion: motion, outline: outline)
    }
}
#endif
