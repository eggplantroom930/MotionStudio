import CoreVideo
import CoreGraphics
import Foundation
import Vision

enum TrackingMode: String, CaseIterable, Codable, Identifiable {
    case vision
    case opticalFlowFast
    case opticalFlowAccurate
    case opticalFlowPlanar
    case opticalFlowSpatial
    case opticalFlowXFeat

    var id: Self { self }

    var title: String {
        switch self {
        case .vision: "기존 Vision"
        case .opticalFlowFast: "OpenCV 고속"
        case .opticalFlowAccurate: "OpenCV 고정밀 다중점"
        case .opticalFlowPlanar: "OpenCV 평면"
        case .opticalFlowSpatial: "OpenCV 입체 물체 · 자세 변화"
        case .opticalFlowXFeat: "입체 물체 · XFeat 복귀 모델"
        }
    }

    var loadTitle: String {
        let tier: String
        switch self {
        case .vision, .opticalFlowFast: tier = "가벼움"
        case .opticalFlowAccurate, .opticalFlowPlanar: tier = "균형"
        case .opticalFlowSpatial, .opticalFlowXFeat: tier = "보통"
        }
        return "\(title) · \(tier)"
    }

    static var available: [Self] {
        #if MOTIONSTUDIO_OPENCV
        allCases.filter { $0 != .opticalFlowXFeat || xfeatURL != nil }
        #else
        [.vision]
        #endif
    }

    static var xfeatURL: URL? {
        #if MOTIONSTUDIO_AI
        Bundle.main.url(forResource: "xfeat", withExtension: "onnx")
        #else
        nil
        #endif
    }

    var analysisEdge: CGFloat {
        switch self {
        case .vision: 960
        case .opticalFlowFast: 720
        case .opticalFlowAccurate, .opticalFlowPlanar, .opticalFlowSpatial, .opticalFlowXFeat: 1440
        }
    }

    func makeBackend(region: CGRect, geometry: VideoGeometry, encodedOutline: [CGPoint]? = nil) throws -> any FrameTracking {
        switch self {
        case .vision:
            return VisionFrameTracker(region: region)
        case .opticalFlowFast, .opticalFlowAccurate, .opticalFlowPlanar, .opticalFlowSpatial, .opticalFlowXFeat:
            #if MOTIONSTUDIO_OPENCV
            return try OpenCVFrameTracker(mode: self, region: region, geometry: geometry, encodedOutline: encodedOutline)
            #else
            throw TrackingBackendError.unavailable
            #endif
        }
    }
}

enum TrackingBackendError: LocalizedError {
    case unavailable
    case processingFailed

    var errorDescription: String? {
        switch self {
        case .unavailable: "이 빌드에서 선택한 추적 엔진을 사용할 수 없습니다."
        case .processingFailed: "OpenCV에서 추적 프레임을 처리하지 못했습니다."
        }
    }
}

struct FrameObservation {
    // Vision-style normalized bounds, with a bottom-left origin.
    let bounds: CGRect?
    let confidence: Float?
    var motion: TrackingMotion?
    var outline: [PixelPoint]?
}

protocol FrameTracking: AnyObject {
    func observe(_ frame: CVPixelBuffer, seed: Bool) throws -> FrameObservation
}

private final class VisionFrameTracker: FrameTracking {
    private let handler = VNSequenceRequestHandler()
    private let request: VNTrackObjectRequest

    init(region: CGRect) {
        request = VNTrackObjectRequest(detectedObjectObservation: VNDetectedObjectObservation(boundingBox: region))
        request.trackingLevel = .accurate
    }

    func observe(_ frame: CVPixelBuffer, seed: Bool) throws -> FrameObservation {
        try handler.perform([request], on: frame)
        let current = request.results?.first as? VNDetectedObjectObservation
        let confidence = current?.confidence
        if let current, seed || (current.confidence >= TrackingEngine.minimumConfidence &&
                                 !current.boundingBox.isEmpty && ViewportTransform.bounds.contains(current.boundingBox)) {
            request.inputObservation = current
            return FrameObservation(bounds: current.boundingBox, confidence: current.confidence)
        }
        return FrameObservation(bounds: nil, confidence: confidence?.isFinite == true ? confidence : nil)
    }
}
