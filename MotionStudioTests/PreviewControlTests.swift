import CoreGraphics
import XCTest
@testable import MotionStudio

final class PreviewControlTests: XCTestCase {
    func testAutomaticFillCoversTheFrameAtTheZoomLimit() {
        let frame = ViewportTransform.bounds
        let shift = CGVector(dx: 0.42, dy: -0.37)
        let black = StabilizationViewport(zoom: 1, edges: .black, maximumShift: 0.42)
        let fill = StabilizationViewport(zoom: 1, edges: .fill, maximumShift: 0.42)
        XCTAssertFalse(black.transform(translation: shift).visibleRegion(for: frame).contains(frame))
        XCTAssertEqual(fill.zoom, 2.5)
        let covered = fill.transform(translation: shift).visibleRegion(for: frame).insetBy(dx: -0.000001, dy: -0.000001)
        XCTAssertTrue(covered.contains(frame))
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
