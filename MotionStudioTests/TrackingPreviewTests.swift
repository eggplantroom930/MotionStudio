import AVFoundation
import XCTest
@testable import MotionStudio

final class TrackingPreviewTests: XCTestCase {
    func testConsensusRejectsDistantTracksAndKeepsSourcePTS() throws {
        let times = [0, 29, 71, 103].map { CMTime(value: Int64($0), timescale: 1000) }
        let metadata = VideoMetadata(fileName: "VFR.mov", width: 400, height: 400, displayWidth: 400, displayHeight: 400,
                                     durationSeconds: 0.15, nominalFrameRate: nil, codec: "avc1", bitsPerComponent: 8,
                                     colorPrimaries: nil, transferFunction: nil, yCbCrMatrix: nil, hasAudio: false)
        func track(_ positions: [CGFloat]) -> TrackingResult {
            .init(source: metadata, termination: .endOfClip, samples: positions.enumerated().map { index, x in
                .init(frameIndex: index, presentationTime: MediaTimestamp(times[index]), state: index == 0 ? .seed : .tracked,
                      bounds: PixelRect(CGRect(x: x, y: 50, width: 50, height: 40)), confidence: 0.8)
            })
        }
        let (result, disputes) = try TrackingAnalysisPipeline.combine(
            [track([30, 40, 50, 60]), track([30, 42, 95, 62]), track([30, 150, 160, 64])],
            frames: 0...3, times: times, method: .confidence)
        XCTAssertEqual(result.samples.map(\.presentationTime), times.map(MediaTimestamp.init))
        XCTAssertEqual(disputes, [1, 2])
        XCTAssertEqual(try XCTUnwrap(result.sample(at: 1)?.bounds?.x), 41, accuracy: 0.001)
        XCTAssertEqual(result.sample(at: 2)?.state, .lost)
        XCTAssertEqual(result.recoveredCount, 1)
    }

    func testExportJobOnlyReaches100AtDelivery() {
        let partial = ExportProgress(fraction: 0.5, stage: .rendering).duringJob(1, of: 2)
        XCTAssertEqual(partial.percentage, 74)
        XCTAssertEqual(ExportProgress.completed.duringJob(1, of: 2).percentage, 99)
        XCTAssertEqual(ExportProgress.completed.percentage, 100)
    }

    func testSubjectPointArrivesAtBothScreenTargetsUnderManualZoom() async throws {
        let samples = (0...10).map { index in
            sample(index: index, time: CMTime(value: Int64(index), timescale: 10), x: 45 + CGFloat(index))
        }
        let preview = try await makePreview(samples: samples)
        var framing = StabilizationFraming()
        framing.placement = .move
        framing.subject = CGPoint(x: 0.7, y: 0.24)
        framing.start = CGPoint(x: 0.25, y: 0.4)
        framing.end = CGPoint(x: 0.75, y: 0.65)
        framing.startTime = MediaTimestamp(CMTime(value: 2, timescale: 10))
        framing.endTime = MediaTimestamp(CMTime(value: 8, timescale: 10))
        for (index, expected) in [(2, framing.start), (5, CGPoint(x: 0.5, y: 0.525)), (8, framing.end)] {
            let time = CMTime(value: Int64(index), timescale: 10)
            let frame = try XCTUnwrap(preview.frame(at: time, strength: 1, framing: framing, zoom: 1.3))
            let raw = try XCTUnwrap(frame.subjectPoint)
            let point = ViewportTransform(translation: frame.translation, zoom: 1.3).visiblePoint(for: raw)
            XCTAssertEqual(point.x, expected.x, accuracy: 0.0001)
            XCTAssertEqual(point.y, expected.y, accuracy: 0.0001)
            let local = try XCTUnwrap(preview.subjectAnchor(at: time, sourcePoint: raw))
            XCTAssertEqual(local.x, framing.subject.x, accuracy: 0.0001)
            XCTAssertEqual(local.y, framing.subject.y, accuracy: 0.0001)
        }
    }

    func testCropRoomCanEaseOneAxisWithoutMovingTheOther() {
        var framing = StabilizationFraming()
        framing.usesCropRoom = true
        framing.cropRoomStrength = 1
        let margin = CGFloat(0.1)
        XCTAssertEqual(framing.reframe(0.025, margin: margin), 0.025)
        let right = framing.reframe(0.2, margin: margin)
        XCTAssertGreaterThan(right, 0.06)
        XCTAssertLessThan(right, margin)
        XCTAssertEqual(framing.reframe(-0.2, margin: margin), -right, accuracy: 0.0001)
        framing.cropRoomStrength = 0.5
        XCTAssertEqual(framing.reframe(0.2, margin: margin), (right + 0.2) / 2, accuracy: 0.0001)
    }
    func testStrengthLocksTheTargetInOrientedDisplayCoordinates() async throws {
        let preview = try await makeRotatedPreview()
        let time = CMTime(value: 5, timescale: 30)
        let original = try XCTUnwrap(preview.frame(at: time, strength: 0))
        let half = try XCTUnwrap(preview.frame(at: time, strength: 0.5))
        let locked = try XCTUnwrap(preview.frame(at: time, strength: 1))
        let seed = try XCTUnwrap(preview.frame(at: CMTime(value: 4, timescale: 30), strength: 1))
        let originalRegion = try XCTUnwrap(original.region)
        let halfTransform = ViewportTransform(translation: half.translation, zoom: 1)
        let halfRegion = halfTransform.visibleRegion(for: try XCTUnwrap(half.region))
        let lockedRegion = ViewportTransform(translation: locked.translation, zoom: 1)
            .visibleRegion(for: try XCTUnwrap(locked.region))
        let seedRegion = try XCTUnwrap(seed.region)

        XCTAssertEqual(original.translation, .zero)
        XCTAssertEqual(halfRegion.midX, 0.6, accuracy: 0.0001)
        XCTAssertEqual(halfRegion.midY, 0.4, accuracy: 0.0001)
        XCTAssertEqual(lockedRegion.midX, seedRegion.midX, accuracy: 0.0001)
        XCTAssertEqual(lockedRegion.midY, seedRegion.midY, accuracy: 0.0001)

        let source = halfTransform.sourceRegion(for: halfRegion)
        XCTAssertEqual(source.midX, originalRegion.midX, accuracy: 0.0001)
        XCTAssertEqual(source.midY, originalRegion.midY, accuracy: 0.0001)
    }

    func testTrackingLossEasesCorrectionBackToOriginal() async throws {
        let preview = try await makeRotatedPreview()
        XCTAssertNil(preview.frame(at: CMTime(value: 3, timescale: 30), strength: 1))

        let last = try XCTUnwrap(preview.frame(at: CMTime(value: 5, timescale: 30), strength: 1))
        let lossTime = CMTime(value: 6, timescale: 30)
        let lost = try XCTUnwrap(preview.frame(at: lossTime, strength: 1))
        let halfway = CMTimeAdd(lossTime, CMTime(value: 1, timescale: 8))
        let release = try XCTUnwrap(preview.frame(at: halfway, strength: 1))

        XCTAssertNil(lost.region)
        XCTAssertEqual(lost.translation, last.translation)
        XCTAssertNil(release.region)
        XCTAssertEqual(release.translation.dx, last.translation.dx * 0.5, accuracy: 0.0001)
        XCTAssertEqual(release.translation.dy, last.translation.dy * 0.5, accuracy: 0.0001)
        XCTAssertNil(preview.frame(at: CMTimeAdd(lossTime, CMTime(value: 3, timescale: 10)), strength: 1))
    }

    func testInterpolatesUsingIrregularPresentationTimesWithoutLaggingSteadyMotion() async throws {
        let times: [Int64] = [600, 635, 710, 763]
        let samples = times.enumerated().map { index, time in
            sample(index: index, time: CMTime(value: time, timescale: 1000), x: 40 + CGFloat(time - 600) / 5)
        }
        let preview = try await makePreview(samples: samples)
        let between = try XCTUnwrap(preview.frame(at: CMTime(value: 660, timescale: 1000), strength: 1))
        let last = try XCTUnwrap(preview.frame(at: CMTime(value: 763, timescale: 1000), strength: 1))

        XCTAssertEqual(between.translation.dx, -12.0 / 200, accuracy: 0.0001)
        XCTAssertEqual(last.translation.dx, -32.6 / 200, accuracy: 0.0001)
    }

    func testSuppressesFrameToFrameJitterInTheCorrection() async throws {
        // The target moves at a constant rate beneath alternating four-pixel tracking errors.
        let samples = (0..<36).map { index in
            sample(index: index, time: CMTime(value: Int64(index), timescale: 30),
                   x: 25 + CGFloat(index) * 2 + (index.isMultiple(of: 2) ? 4 : -4))
        }
        let preview = try await makePreview(samples: samples)
        let translations = try (10...25).map { index in
            try XCTUnwrap(preview.frame(at: CMTime(value: Int64(index), timescale: 30), strength: 1)).translation.dx
        }

        for (previous, current) in zip(translations, translations.dropFirst()) {
            XCTAssertEqual(current - previous, -2.0 / 200, accuracy: 0.004)
        }
    }

    func testZoomMarginCanCancelResidualTargetMovementWithoutExposingEdges() async throws {
        let samples = (0..<36).map { index in
            sample(index: index, time: CMTime(value: Int64(index), timescale: 30),
                   x: 25 + CGFloat(index) * 0.3 + (index.isMultiple(of: 2) ? 3 : -3))
        }
        let preview = try await makePreview(samples: samples)
        let viewport = StabilizationViewport(zoom: 1.5, edges: .fill)
        let positions = try (10...25).map { index in
            let frame = try XCTUnwrap(preview.frame(at: CMTime(value: Int64(index), timescale: 30),
                                                    strength: 1, cropMargin: viewport.cropMargin))
            return viewport.transform(translation: frame.translation).visibleRegion(for: try XCTUnwrap(frame.region)).midX
        }
        XCTAssertEqual(try XCTUnwrap(positions.max()) - XCTUnwrap(positions.min()), 0, accuracy: 0.0001)
    }

    private func makeRotatedPreview() async throws -> TrackingPreview {
        let samples = [
            TrackSample(frameIndex: 4, presentationTime: MediaTimestamp(CMTime(value: 4, timescale: 30)),
                        state: .seed, bounds: PixelRect(CGRect(x: 50, y: 20, width: 20, height: 20)), confidence: nil),
            TrackSample(frameIndex: 5, presentationTime: MediaTimestamp(CMTime(value: 5, timescale: 30)),
                        state: .tracked, bounds: PixelRect(CGRect(x: 90, y: 40, width: 20, height: 20)), confidence: 1),
            TrackSample(frameIndex: 6, presentationTime: MediaTimestamp(CMTime(value: 6, timescale: 30)),
                        state: .lost, bounds: nil, confidence: 0.2)
        ]
        return try await makePreview(samples: samples, transform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 100, ty: 0))
    }

    private func makePreview(samples: [TrackSample], transform: CGAffineTransform = .identity) async throws -> TrackingPreview {
        let geometry = try VideoGeometry(encodedSize: CGSize(width: 200, height: 100), preferredTransform: transform)
        let source = VideoMetadata(
            fileName: "clip.mov", width: 200, height: 100,
            displayWidth: Int(geometry.displaySize.width), displayHeight: Int(geometry.displaySize.height),
            durationSeconds: 2, nominalFrameRate: nil, codec: "avc1",
            bitsPerComponent: nil, colorPrimaries: nil, transferFunction: nil, yCbCrMatrix: nil, hasAudio: false
        )
        let termination: TrackingResult.Termination = samples.last?.state == .lost ? .targetLost : .endOfClip
        let result = TrackingResult(source: source, termination: termination, samples: samples)
        return try await TrackingPreview.prepare(result: result, geometry: geometry)
    }

    private func sample(index: Int, time: CMTime, x: CGFloat) -> TrackSample {
        TrackSample(frameIndex: index, presentationTime: MediaTimestamp(time), state: index == 0 ? .seed : .tracked,
                    bounds: PixelRect(CGRect(x: x, y: 20, width: 20, height: 20)), confidence: 1)
    }
}
