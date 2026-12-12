#if MOTIONSTUDIO_OPENCV
import CoreGraphics
import CoreVideo
#if canImport(OpenCVTrackingBridge)
import OpenCVTrackingBridge
#endif

final class OpenCVFrameTracker: FrameTracking {
    private let tracker: OpaquePointer
    private let geometry: VideoGeometry

    init(mode: TrackingMode, region: CGRect, geometry: VideoGeometry) throws {
        let nativeMode: Int32
        switch mode {
        case .opticalFlowFast: nativeMode = 0
        case .opticalFlowAccurate: nativeMode = 1
        case .opticalFlowPlanar: nativeMode = 2
        case .vision: throw TrackingBackendError.unavailable
        }
        guard let tracker = ms_cv_tracker_create(nativeMode, region.minX, 1 - region.maxY, region.width, region.height) else {
            throw TrackingBackendError.processingFailed
        }
        self.tracker = tracker
        self.geometry = geometry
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
        return FrameObservation(bounds: bounds, confidence: Float(result.confidence), motion: motion)
    }
}
#endif
