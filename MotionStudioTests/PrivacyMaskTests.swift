import CoreImage
import XCTest
@testable import MotionStudio

final class PrivacyMaskTests: XCTestCase {
    private let source = CGSize(width: 160, height: 100)
    private let bounds = CGRect(x: 0.15, y: 0.18, width: 0.35, height: 0.30)

    func testLegacyDataAndManualKeyframesSurviveRescanAndRoundTrip() throws {
        struct Legacy: Encodable { let regions: [[CGRect]] }
        let encoded = try PropertyListEncoder().encode(Legacy(regions: [[bounds]]))
        var document = try PropertyListDecoder().decode(PlateTrackResult.self, from: encoded)
        XCTAssertEqual(document.masks(at: 0), [bounds])
        let shape = PrivacyShape(bounds, form: .quad)
        let manual = PrivacySample(frame: 5, shape: shape, confidence: nil, state: .manual)
        var mask = PrivacyMask(name: "수동 번호판", kind: .plate, samples: [manual])
        mask.enabled = false
        document.objects = [mask]
        let same = PrivacySample(frame: 5, shape: shape, confidence: 0.84, state: .detected)
        let new = PrivacyMask(name: "감지 결과", kind: .plate, samples: [same])
        document.mergeAnalysis(PlateTrackResult(objects: [new], coverage: nil))
        XCTAssertEqual(document.objects, [mask])
        XCTAssertEqual(document.layers(at: 5).count, 0)
        let saved = try PropertyListEncoder().encode(document)
        XCTAssertEqual(try PropertyListDecoder().decode(PlateTrackResult.self, from: saved), document)
    }

    func testInterpolateEachQuadVertexAndEffectWithoutReplacingAnchors() throws {
        let start = PrivacyShape(bounds, form: .quad)
        var end = start
        end.vertices[1].x += 0.20
        let keyA = PrivacySample(frame: 10, shape: start, confidence: nil, state: .manual, effect: PrivacyEffect(strength: 20))
        let keyB = PrivacySample(frame: 20, shape: end, confidence: nil, state: .manual, effect: PrivacyEffect(strength: 80))
        let object = PrivacyMask(name: "plate", kind: .plate, samples: [keyA, keyB])
        let middle = try XCTUnwrap(object.sample(at: 15))
        let vertices = try XCTUnwrap(middle.shape?.vertices)
        XCTAssertEqual(vertices[0], start.vertices[0])
        XCTAssertEqual(vertices[1].x, start.vertices[1].x + 0.10, accuracy: 0.0001)
        XCTAssertEqual(middle.effect?.strength, 50)
        XCTAssertNil(object.sample(at: 9))
        XCTAssertEqual(object.sample(at: 10), keyA)
        XCTAssertEqual(object.sample(at: 20), keyB)
    }

    func testQuadrilateralOccludesOnlyItsShapeBeforeCameraTransform() {
        let extent = CGRect(origin: .zero, size: source)
        let original = CIImage(color: .white).cropped(to: extent)
        var shape = PrivacyShape(bounds, form: .quad)
        shape.vertices[0].x += 0.18
        let effects = [PrivacyLayer(shape: shape, effect: PrivacyEffect(padding: 0), inverted: false)]
        let masked = PlateRedaction.render(original, regions: [], cover: .mosaic, layers: effects, sourceSize: source)
        XCTAssertLessThan(value(masked, x: 58, y: 66), 8)
        XCTAssertGreaterThan(value(masked, x: 28, y: 78), 245)

        let transform = ViewportTransform(translation: CGVector(dx: 0.10, dy: 0.03), zoom: 1.15)
        let centered = VideoPhotoExport.renderSourceViewport(masked, transform: transform)
        let point = transform.visiblePoint(for: CGPoint(x: 58 / source.width, y: (source.height - 66) / source.height))
        XCTAssertLessThan(value(centered, x: (point.x * source.width).rounded(), y: ((1 - point.y) * source.height).rounded()), 8)
    }

    func testTilingMergesDuplicateAndReviewRemainsRequiredOutsideROI() {
        var settings = PrivacyAnalysis()
        settings.tiles = 3
        let tiles = settings.tiles(in: PrivacyAnalysis.unit, raster: CGSize(width: 6000, height: 4000))
        XCTAssertEqual(tiles.count, 7)
        XCTAssertTrue(tiles[1].intersects(tiles[2]))
        let candidates = [
            PrivacyDetection(bounds: bounds, confidence: 0.95),
            PrivacyDetection(bounds: bounds.offsetBy(dx: 0.01, dy: 0), confidence: 0.80),
            PrivacyDetection(bounds: bounds.offsetBy(dx: 0.52, dy: 0), confidence: 0.71),
        ]
        let merged = PrivacyDetector.merge(candidates, overlap: 0.4, limit: 18)
        XCTAssertEqual(merged.count, 2)
        XCTAssertTrue(merged[0].bounds.contains(candidates[1].bounds))
        var checked = PlateTrackResult(coverage: [PrivacyCoverage(kind: .plate, frames: 2...6, roi: bounds)])
        XCTAssertTrue(checked.needsReview(at: 3))
        checked.reviewed = [2...4]
        XCTAssertFalse(checked.needsReview(at: 3))
        XCTAssertTrue(checked.needsReview(at: 6))
    }

    func testOpaqueInversionNeverRestoresAPreviouslyRedactedRegion() {
        let original = CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: source))
        let shape = PrivacyShape(bounds, form: .rectangle)
        let blackout = PrivacyEffect(padding: 0)
        let layers = [
            PrivacyLayer(shape: shape, effect: blackout, inverted: false),
            PrivacyLayer(shape: shape, effect: blackout, inverted: true),
        ]
        let result = PlateRedaction.render(original, regions: [], cover: .mosaic, layers: layers, sourceSize: source)
        XCTAssertLessThan(value(result, x: 48, y: 68), 8)
        XCTAssertLessThan(value(result, x: 120, y: 38), 8)
    }

    func testBidirectionalMaskReplayPreservesManualAnchorAndOtherFrames() async throws {
        let url = try XCTUnwrap(fixtureBundle.url(forResource: "moving-plate", withExtension: "mp4"))
        let clip = try await MediaImport.open(url)
        let silhouette = PrivacyShape(CGRect(x: 0.20, y: 0.31, width: 0.46, height: 0.34), form: .quad)
        let pastAnchor = PrivacySample(frame: 0, shape: silhouette, confidence: nil, state: .manual)
        let current = PrivacySample(frame: 4, shape: silhouette, confidence: nil, state: .manual)
        let mask = PrivacyMask(name: "번호판", kind: .plate, samples: [pastAnchor, current])
        let result = try await PrivacyTracker.retrack(mask, seed: current, in: clip, range: 1...7, direction: .both,
                                                      settings: PrivacyAnalysis()) { _ in }
        XCTAssertEqual(result.id, mask.id)
        XCTAssertEqual(result.samples.map(\.frame), Array(0...7))
        XCTAssertEqual(result.sample(at: 0), pastAnchor)
        XCTAssertEqual(result.sample(at: 4), current)
        XCTAssertNil(result.sample(at: 8))
    }

    #if MOTIONSTUDIO_AI
    func testOfficialPlateModelOnOrientedImageWithManualReviewGeometry() throws {
        let selected = PrivacyModel.balancedPlate
        let filename = try XCTUnwrap(selected.file)
        guard let weights = fixtureBundle.url(forResource: filename, withExtension: nil) else {
            throw XCTSkip("The iPad simulator workflow installs the pinned detector test resources.")
        }
        let url = try XCTUnwrap(fixtureBundle.url(forResource: "moving-plate-first", withExtension: "png"))
        let image = try XCTUnwrap(CIImage(contentsOf: url))
        let regions = try PrivacyDetector(model: selected, modelFile: weights).detect(in: image, settings: PrivacyAnalysis())
        let box = CGRect(x: CGFloat(86) / 400, y: CGFloat(79) / 224,
                         width: CGFloat(167) / 400, height: CGFloat(57) / 224)
        let match = try XCTUnwrap(regions.first(where: { PrivacyDetection.overlap($0.bounds, box) >= 0.50 }))
        let geometry = try VideoGeometry(encodedSize: image.extent.size,
                                         preferredTransform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: image.extent.height, ty: 0))
        XCTAssertEqual(geometry.displayRect(fromSourcePixels: geometry.sourcePixels(fromVisionRect: geometry.visionRect(fromDisplayRect: match.bounds))).midY,
                       match.bounds.midY, accuracy: 0.000001)
    }
    #endif

    private var fixtureBundle: Bundle {
        #if SWIFT_PACKAGE
        .module
        #else
        Bundle(for: Self.self)
        #endif
    }

    private func value(_ image: CIImage, x: CGFloat, y: CGFloat) -> UInt8 {
        let context = CIContext(options: [.useSoftwareRenderer: true])
        var pixels = [UInt8](repeating: 0, count: 4)
        pixels.withUnsafeMutableBytes { buffer in
            context.render(image, toBitmap: buffer.baseAddress!, rowBytes: 4, bounds: CGRect(x: x, y: y, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        }
        return pixels[0]
    }
}
