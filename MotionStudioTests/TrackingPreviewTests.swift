import AVFoundation
import XCTest
@testable import MotionStudio

final class TrackingPreviewTests: XCTestCase {
    func testStrengthLocksTheTargetInOrientedDisplayCoordinates() throws {
        let preview = try makePreview()
        XCTAssertTrue(preview.result.hasTrackedFrames)

        let original = try XCTUnwrap(preview.frame(at: 5, strength: 0))
        let half = try XCTUnwrap(preview.frame(at: 5, strength: 0.5))
        let locked = try XCTUnwrap(preview.frame(at: 5, strength: 1))
        let seed = try XCTUnwrap(preview.frame(at: 4, strength: 1))

        XCTAssertEqual(original.translation, .zero)
        XCTAssertEqual(half.region.midX, 0.6, accuracy: 0.0001)
        XCTAssertEqual(half.region.midY, 0.4, accuracy: 0.0001)
        XCTAssertEqual(locked.region.midX, seed.region.midX, accuracy: 0.0001)
        XCTAssertEqual(locked.region.midY, seed.region.midY, accuracy: 0.0001)

        let source = half.sourceRegion(for: half.region)
        XCTAssertEqual(source.midX, original.region.midX, accuracy: 0.0001)
        XCTAssertEqual(source.midY, original.region.midY, accuracy: 0.0001)
    }

    func testTrackingPreviewLeavesFramesOutsideCoverageUnchanged() throws {
        let preview = try makePreview()
        XCTAssertNil(preview.frame(at: 3, strength: 1))
        XCTAssertNil(preview.frame(at: 6, strength: 1))
        XCTAssertNil(preview.frame(at: 7, strength: 1))
    }

    private func makePreview() throws -> TrackingPreview {
        let geometry = try VideoGeometry(
            encodedSize: CGSize(width: 200, height: 100),
            preferredTransform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 100, ty: 0)
        )
        let source = VideoMetadata(
            fileName: "portrait.mov", width: 200, height: 100, displayWidth: 100, displayHeight: 200,
            durationSeconds: 1, nominalFrameRate: nil, codec: "avc1",
            bitsPerComponent: nil, colorPrimaries: nil, transferFunction: nil, yCbCrMatrix: nil, hasAudio: false
        )
        let result = TrackingResult(source: source, termination: .targetLost, samples: [
            TrackSample(frameIndex: 4, presentationTime: MediaTimestamp(CMTime(value: 4, timescale: 30)),
                        state: .seed, bounds: PixelRect(CGRect(x: 50, y: 20, width: 20, height: 20)), confidence: nil),
            TrackSample(frameIndex: 5, presentationTime: MediaTimestamp(CMTime(value: 5, timescale: 30)),
                        state: .tracked, bounds: PixelRect(CGRect(x: 90, y: 40, width: 20, height: 20)), confidence: 1),
            TrackSample(frameIndex: 6, presentationTime: MediaTimestamp(CMTime(value: 6, timescale: 30)),
                        state: .lost, bounds: nil, confidence: 0.2)
        ])
        return TrackingPreview(result: result, geometry: geometry)
    }
}
