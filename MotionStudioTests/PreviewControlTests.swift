import CoreGraphics
import CoreImage
import CoreMedia
import AVFoundation
import XCTest
@testable import MotionStudio

final class PreviewControlTests: XCTestCase {
    func testTwoFingerPanAfterZoomKeepsTheImageInsideTheViewport() {
        let original = InspectionViewport(scale: 2, offset: CGPoint(x: -0.5, y: -0.5))
        let start = CGPoint(x: 0.3, y: 0.7)
        let shifted = original.transformed(by: 1, from: start, to: CGPoint(x: 0.5, y: 0.4))
        XCTAssertEqual(shifted.scale, 2)
        XCTAssertEqual(shifted.offset.x, -0.3, accuracy: 0.00001)
        XCTAssertEqual(shifted.offset.y, -0.8, accuracy: 0.00001)
        let fitted = shifted.transformed(by: 0.1, from: start, to: .zero)
        XCTAssertEqual(fitted, InspectionViewport())
    }

    func testSpeedCorrectionSupportsRecedingSubjects() throws {
        let samples: [(CGFloat, CGSize)] = (0...40).map { index in
            let time = CGFloat(index) / 10
            let size = exp(-0.09 * time - 0.19 * max(0, time - 2))
            return (time, CGSize(width: size, height: size))
        }
        for mode in SpeedAnalysisMode.available {
            let curve = try XCTUnwrap(ApproachSpeedCurve(samples: samples, mode: mode))
            XCTAssertGreaterThan(curve.rate(at: 1, strength: 1), 1.03, mode.title)
            XCTAssertLessThan(curve.rate(at: 3, strength: 1), 0.97, mode.title)
        }
    }

    func testPinchKeepsTheTouchedPointAndReturnsToFit() {
        let anchor = CGPoint(x: 0.28, y: 0.71)
        let enlarged = InspectionViewport().magnified(by: 2.5, at: anchor)
        XCTAssertEqual(enlarged.scale, 2.5)
        XCTAssertEqual(anchor.x * enlarged.scale + enlarged.offset.x, anchor.x, accuracy: 0.000001)
        XCTAssertEqual(anchor.y * enlarged.scale + enlarged.offset.y, anchor.y, accuracy: 0.000001)
        XCTAssertEqual(enlarged.magnified(by: 0.2, at: anchor), InspectionViewport())
        XCTAssertEqual(enlarged.magnified(by: .infinity, at: anchor), enlarged)
        XCTAssertEqual(enlarged.magnified(by: 4, at: anchor).scale, 6)
    }

    func testRecoveredPreviewResumesWithoutDrawingAGuessedSubjectInTheGap() async throws {
        let metadata = VideoMetadata(fileName: "gap.mov", width: 400, height: 300, displayWidth: 400, displayHeight: 300,
                                     durationSeconds: 1, nominalFrameRate: 10, codec: "avc1", bitsPerComponent: 8,
                                     colorPrimaries: nil, transferFunction: nil, yCbCrMatrix: nil, hasAudio: false)
        let geometry = try VideoGeometry(encodedSize: CGSize(width: 400, height: 300), preferredTransform: .identity)
        func timestamp(_ frame: Int) -> CMTime { CMTime(value: Int64(frame), timescale: 10) }
        let samples = (0...9).map { index -> TrackSample in
            let hidden = (3...5).contains(index)
            let box = CGRect(x: 100 + CGFloat(index) * 6, y: 90, width: 70, height: 55)
            return TrackSample(frameIndex: index, presentationTime: MediaTimestamp(timestamp(index)),
                               state: hidden ? .lost : (index == 0 ? .seed : .tracked),
                               bounds: hidden ? nil : PixelRect(box), confidence: hidden ? 0 : 0.9)
        }
        let result = TrackingResult(source: metadata, termination: .endOfClip, samples: samples)
        let preview = try await TrackingPreview.prepare(result: result, geometry: geometry)
        XCTAssertEqual(result.recoveredCount, 1)
        XCTAssertNil(preview.frame(at: timestamp(4), strength: 1)?.region)
        XCTAssertNil(preview.subjectAnchor(at: timestamp(4), sourcePoint: CGPoint(x: 0.4, y: 0.4)))
        XCTAssertNotNil(preview.frame(at: timestamp(6), strength: 1)?.region)
        XCTAssertEqual(preview.lastTime, timestamp(9))
        XCTAssertEqual(result.subset(in: 4...9)?.samples.first?.frameIndex, 6)

        let ended = TrackingResult(source: metadata, termination: .targetLost, samples: Array(samples.prefix(4)))
        let corrected = TrackingResult(source: metadata, termination: .endOfClip, samples: Array(samples.suffix(4)))
        let merged = ended.replacingSuffix(with: corrected, timestamps: (0...9).map(timestamp))
        XCTAssertEqual(merged.samples.map(\.frameIndex), Array(0...9))
        XCTAssertEqual(Array(merged.samples.prefix(4)), ended.samples)
        XCTAssertEqual(merged.sample(at: 4)?.state, .lost)
        XCTAssertEqual(merged.sample(at: 5)?.state, .lost)
        XCTAssertEqual(merged.sample(at: 6), corrected.samples.first)
    }

    #if os(iOS)
    @MainActor
    func testCutNameAndDeleteCanBeUndoneAndRedone() async throws {
        let model = EditorModel()
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "moving-subject", withExtension: "mp4"))
        let imported = await model.importVideo { try await MediaImport.open(fixture) }
        XCTAssertTrue(imported)
        model.seek(to: 8)
        model.splitAtPlayhead()
        XCTAssertEqual(model.cuts.count, 2)
        model.renameSelectedCut("두 번째 컷")
        XCTAssertEqual(model.selectedCutName, "두 번째 컷")
        model.undoTimelineEdit()
        try await settleHistory(model)
        XCTAssertNil(model.selectedCutName)
        model.redoTimelineEdit()
        try await settleHistory(model)
        XCTAssertEqual(model.selectedCutName, "두 번째 컷")
        model.deleteTimelineCut(ripple: true)
        XCTAssertEqual(model.cuts.count, 1)
        model.undoTimelineEdit()
        try await settleHistory(model)
        XCTAssertEqual(model.cuts.count, 2)
        XCTAssertEqual(model.selectedCutName, "두 번째 컷")
    }

    @MainActor
    private func settleHistory(_ model: EditorModel) async throws {
        for _ in 0..<100 where model.isOpeningCut { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(model.isOpeningCut)
    }
    #endif

    func testAIMotionFitRejectsOutliersAndKeepsRotationAndScale() throws {
        var samples: [AIMotionFit.Match] = []
        for index in 0..<9 {
            let x = CGFloat(20 + (index % 3) * 13)
            let y = CGFloat(40 + (index / 3) * 11)
            let original = CGPoint(x: x, y: y)
            let movedX: CGFloat = x * 1.14 - y * 0.18 + 15
            let movedY: CGFloat = x * 0.18 + y * 1.14 - 8
            let point = index < 7 ? CGPoint(x: movedX, y: movedY) : CGPoint(x: 192, y: 188)
            samples.append(.init(origin: original, observed: point, confidence: 0.95))
        }
        let fitted = try XCTUnwrap(AIMotionFit.fit(samples))
        XCTAssertEqual(fitted.inliers, 7)
        XCTAssertEqual(fitted.a, 1.14, accuracy: 0.001)
        XCTAssertEqual(fitted.b, 0.18, accuracy: 0.001)
        XCTAssertEqual(fitted.tx, 15, accuracy: 0.001)
        XCTAssertEqual(fitted.ty, -8, accuracy: 0.001)
    }

    func testCinematicViewportKeepsAllFourEdgesInsideTheSourceThroughTheClip() throws {
        let plan = try CinematicPlan(requests: [
            .init(time: MediaTimestamp(CMTime(value: 0, timescale: 30)), translation: .zero),
            .init(time: MediaTimestamp(CMTime(value: 15, timescale: 30)), translation: CGPoint(x: 0.19, y: -0.16)),
            .init(time: MediaTimestamp(CMTime(value: 28, timescale: 30)), translation: CGPoint(x: -0.31, y: 0.21)),
            .init(time: MediaTimestamp(CMTime(value: 100, timescale: 30)), translation: .zero),
        ], displaySize: CGSize(width: 1920, height: 1080))
        for tick in 0...200 {
            let frame = plan.transform(at: CMTime(value: Int64(tick), timescale: 60), zoomLimit: 1.18)
            XCTAssertLessThanOrEqual(frame.zoom, 1.180001)
            XCTAssertTrue(frame.visibleRegion(for: ViewportTransform.bounds).contains(ViewportTransform.bounds))
        }
        let start = CMTime(value: 0, timescale: 30)
        let mild = try CinematicPlan(requests: [.init(time: MediaTimestamp(start), translation: CGPoint(x: 0.018, y: 0.005))],
                                    displaySize: CGSize(width: 1920, height: 1080))
        let fitted = mild.transform(at: start, zoomLimit: 1.4)
        XCTAssertEqual(fitted.translation.dx, 0.018, accuracy: 0.000001)
        XCTAssertLessThan(fitted.zoom, 1.045)
        XCTAssertEqual(plan.transform(at: CMTime(value: 100, timescale: 30), zoomLimit: 1.18).zoom, 1)
        XCTAssertEqual(plan.transform(at: CMTime(value: 28, timescale: 30), zoomLimit: 1).translation, .zero)
    }

    func testEdgeFillChangesOnlyUncoveredPixelsAndKeepsManualZoom() {
        let extent = CGRect(x: 0, y: 0, width: 16, height: 16)
        let red = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: extent)
        let green = CIImage(color: CIColor(red: 0, green: 1, blue: 0))
            .cropped(to: CGRect(x: 5, y: 0, width: 3, height: 16))
        let frame = green.composited(over: red)
        let shift = CGVector(dx: 0.25, dy: 0)
        let black = StabilizationViewport(zoom: 1, edges: .black)
        let fill = StabilizationViewport(zoom: 1, edges: .fill)
        XCTAssertEqual(fill.zoom, black.zoom)
        XCTAssertEqual(fill.transform(translation: shift).translation, shift)
        XCTAssertEqual(StabilizationViewport(zoom: 1.37, edges: .fill).zoom, 1.37, accuracy: 0.0001)

        let context = CIContext()
        func rgba(_ viewport: StabilizationViewport, x: CGFloat) -> [UInt8] {
            let rendered = VideoPhotoExport.renderViewport(frame, transform: viewport.transform(translation: shift), edges: viewport.edges)
            XCTAssertEqual(rendered.extent, extent)
            var pixel = Array(repeating: UInt8.zero, count: 4)
            pixel.withUnsafeMutableBytes { bytes in
                context.render(rendered, toBitmap: bytes.baseAddress!, rowBytes: 4, bounds: CGRect(x: x, y: 8, width: 1, height: 1),
                               format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
            }
            return pixel
        }
        XCTAssertLessThan(rgba(black, x: 0)[0], 8)
        XCTAssertGreaterThan(rgba(fill, x: 0)[0], 230)
        XCTAssertGreaterThan(rgba(fill, x: 10)[1], 230)
        XCTAssertEqual(rgba(black, x: 10), rgba(fill, x: 10))
    }

    func testDiamondAndQuadrilateralCanMoveIndividualVertices() {
        let bounds = CGRect(x: 0.2, y: 0.3, width: 0.4, height: 0.4)
        let diamond = SubjectSelection(shape: .diamond, bounds: bounds)
        XCTAssertTrue(diamond.contains(CGPoint(x: 0.4, y: 0.5)))
        XCTAssertFalse(diamond.contains(CGPoint(x: 0.22, y: 0.32)))
        let pulled = diamond.movingVertex(0, by: CGPoint(x: 0.04, y: -0.1))
        XCTAssertEqual(pulled.vertices[0].y, 0.2, accuracy: 0.0001)
        XCTAssertEqual(Array(pulled.vertices.dropFirst()), Array(diamond.vertices.dropFirst()))
        XCTAssertEqual(diamond.movingVertex(0, by: CGPoint(x: 0, y: 0.55)), diamond)
        XCTAssertEqual(SubjectSelection(shape: .ellipse, bounds: bounds).trackingOutline?.count, 24)
        XCTAssertEqual(SubjectSelection(shape: .triangle, bounds: bounds).trackingOutline?.count, 3)
    }

    func testSelectionCanMoveResizeAndDrawNarrowBoxes() {
        let region = CGRect(x: 0.2, y: 0.2, width: 0.25, height: 0.2)
        let tolerance = CGSize(width: 0.04, height: 0.04)
        let minimum = CGSize(width: 0.01, height: 0.01)
        let middle = CGPoint(x: region.midX, y: region.midY)
        let move = RegionSelection.drag(at: middle, in: region, tolerance: tolerance)
        let moved = RegionSelection.update(move, region: region, start: middle, end: CGPoint(x: 1, y: 1), minimum: minimum)
        XCTAssertEqual(moved.maxX, 1, accuracy: 0.0001)
        XCTAssertEqual(moved.maxY, 1, accuracy: 0.0001)
        XCTAssertEqual(moved.width, region.width)

        let right = CGPoint(x: region.maxX, y: region.midY)
        let resize = RegionSelection.drag(at: right, in: region, tolerance: tolerance)
        let resized = RegionSelection.update(resize, region: region, start: right, end: CGPoint(x: 0.7, y: 0.5), minimum: minimum)
        XCTAssertEqual(resized.maxX, 0.7, accuracy: 0.0001)
        XCTAssertEqual(resized.height, region.height, accuracy: 0.0001)

        let strip = RegionSelection.update(.draw, region: nil, start: CGPoint(x: 0.3, y: 0.5),
                                           end: CGPoint(x: 0.8, y: 0.507), minimum: minimum)
        XCTAssertEqual(strip.width, 0.5, accuracy: 0.0001)
        XCTAssertEqual(strip.height, 0.01, accuracy: 0.0001)
    }

    func testApproachBalanceSpeedsUpSlowGrowthAndSlowsRapidGrowth() throws {
        let samples = (0...30).map { index -> (CGFloat, CGSize) in
            let time = CGFloat(index) / 10
            let growth = 0.12 * time + 0.38 * min(1, max(0, time - 1))
            let edge = exp(growth) * 0.16
            return (time, CGSize(width: edge, height: edge))
        }
        let curve = try XCTUnwrap(ApproachSpeedCurve(samples: samples))
        let slow = curve.rate(at: 0.5, strength: 1)
        let fast = curve.rate(at: 1.5, strength: 1)

        XCTAssertGreaterThan(slow, 1)
        XCTAssertLessThan(fast, 1)
        XCTAssertEqual(curve.rate(at: 1.5, strength: 0.5), (fast + 1) / 2, accuracy: 0.0001)
        XCTAssertEqual(curve.rate(at: 1.5, strength: 0), 1)
        XCTAssertEqual(curve.rate(at: 0, strength: 1), 1)
        XCTAssertEqual(curve.rate(at: 3, strength: 1), 1)
    }

    func testApproachBalanceNeedsMeasurableGrowth() {
        let samples = (0...20).map { index in
            (CGFloat(index) / 10, CGSize(width: 0.25, height: 0.2))
        }
        XCTAssertNil(ApproachSpeedCurve(samples: samples))
    }

    func testZoomAndTranslationRoundTripTheSelectedRegion() {
        let transform = ViewportTransform(translation: CGVector(dx: -0.08, dy: 0.05), zoom: 2)
        let region = CGRect(x: 0.44, y: 0.37, width: 0.18, height: 0.11)
        let visible = transform.visibleRegion(for: region)
        let selected = transform.sourceRegion(for: visible)

        XCTAssertEqual(visible.width, 0.36, accuracy: 0.0001)
        XCTAssertEqual(selected.minX, region.minX, accuracy: 0.0001)
        XCTAssertEqual(selected.minY, region.minY, accuracy: 0.0001)
        XCTAssertEqual(selected.width, region.width, accuracy: 0.0001)
        XCTAssertEqual(selected.height, region.height, accuracy: 0.0001)
    }

    func testSelectionAdjustmentsKeepTargetInsideVideo() {
        let start = CGRect(x: 0.3, y: 0.3, width: 0.2, height: 0.2)
        let moved = SelectionComponent.horizontalPosition.setting(1, in: start)
        let resized = SelectionComponent.width.setting(0.45, in: moved)

        XCTAssertEqual(moved.maxX, 1, accuracy: 0.0001)
        XCTAssertEqual(resized.maxX, 1, accuracy: 0.0001)
        XCTAssertEqual(resized.width, 0.45, accuracy: 0.0001)
        XCTAssertEqual(resized.midY, start.midY, accuracy: 0.0001)
        XCTAssertGreaterThan(SelectionComponent.height.setting(0, in: resized).height, 0)
    }
}
