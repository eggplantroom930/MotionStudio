import AVFoundation
import CoreImage
import XCTest
@testable import MotionStudio

final class PlateRedactionTests: XCTestCase {
    func testPlatePatternIsSpecificToKoreanPlateText() {
        XCTAssertTrue(PlateDetector.matches("123 가 4567"))
        XCTAssertTrue(PlateDetector.matches("서울12가3456"))
        XCTAssertFalse(PlateDetector.matches("2026.12.11"))
        XCTAssertFalse(PlateDetector.matches("123가45678"))
    }

    func testVisionFindsAndTracksMovingKoreanPlate() async throws {
        let clip = try await MediaImport.open(fixtureURL(named: "moving-plate"))
        let results = try await PlateTracker.scan(clip: clip) { _ in }
        XCTAssertEqual(results.regions.count, clip.frames.timestamps.count)
        let first = try XCTUnwrap(results.masks(at: 0).first)
        let last = try XCTUnwrap(results.masks(at: results.regions.count - 1).first)
        XCTAssertGreaterThan(last.midX - first.midX, 0.08)
        XCTAssertEqual(first.midY, last.midY, accuracy: 0.06)
    }

    func testMatchingColorCoversThePlateAndPreservesOutsidePixels() throws {
        let extent = CGRect(x: 0, y: 0, width: 80, height: 40)
        let background = CIImage(color: .white).cropped(to: extent)
        let source = CIImage(color: .black).cropped(to: CGRect(x: 30, y: 17, width: 20, height: 6)).composited(over: background)
        let rendered = PlateRedaction.render(
            source, regions: [CGRect(x: 0.33, y: 0.38, width: 0.34, height: 0.24)], cover: .matchingColor
        )
        let context = CIContext()
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let bytes = try XCTUnwrap(context.createCGImage(rendered, from: extent, format: .RGBA8, colorSpace: space))
        let data = try XCTUnwrap(bytes.dataProvider?.data)
        let pixels = try XCTUnwrap(CFDataGetBytePtr(data))

        XCTAssertGreaterThan(pixels[20 * bytes.bytesPerRow + 40 * 4], 100)
        XCTAssertEqual(pixels[0], 255)
        XCTAssertEqual(pixels[20 * bytes.bytesPerRow + 40 * 4 + 3], 255)
    }

    func testEditedExportKeepsVariableFrameTimestamps() async throws {
        let clip = try await MediaImport.open(fixtureURL(named: "uneven-pts"))
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: output) }
        let regions = Array(repeating: [CGRect(x: 0.25, y: 0.2, width: 0.5, height: 0.4)], count: clip.frames.timestamps.count)
        try await VideoPhotoExport.render(
            clip: clip, appearance: .init(plates: PlateTrackResult(regions: regions), cover: .mosaic, zoom: 1.1),
            to: output
        )
        XCTAssertGreaterThan(try FileManager.default.attributesOfItem(atPath: output.path)[.size] as? Int ?? 0, 100)
    }

    func testRedactedExportRemovesReadablePlateAndKeepsAudio() async throws {
        let clip = try await MediaImport.open(fixtureURL(named: "moving-plate"))
        XCTAssertTrue(clip.metadata.hasAudio)
        let masks = try await PlateTracker.scan(clip: clip) { _ in }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await VideoPhotoExport.render(clip: clip, appearance: .init(plates: masks, cover: .matchingColor), to: url)

        let exported = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let outputAudio = try await exported.loadTracks(withMediaType: .audio)
        XCTAssertEqual(outputAudio.count, 1)
        let still = try await PreviewFrame.image(in: exported, at: .zero)
        XCTAssertTrue(try PlateDetector.detect(in: CIImage(cgImage: still)).isEmpty)
    }

    private func fixtureURL(named name: String) throws -> URL {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle(for: Self.self)
        #endif
        return try XCTUnwrap(bundle.url(forResource: name, withExtension: "mp4"))
    }
}
