import AVFoundation
import XCTest
@testable import MotionStudio

final class MediaIntegrationTests: XCTestCase {
    func testImportPreviewAndDecodeKeepSourcePresentationTimes() async throws {
        let source = try fixtureURL()
        let originalBytes = try Data(contentsOf: source)
        let clip = try await MediaImport.open(source)

        XCTAssertEqual(clip.metadata.width, 160)
        XCTAssertEqual(clip.metadata.height, 96)
        XCTAssertEqual(clip.metadata.codec, "avc1")
        let expected = [0, 1, 3, 4, 8, 9, 10].map { CMTime(value: Int64($0), timescale: 30) }
        XCTAssertEqual(clip.frames.timestamps, expected)

        let preview = try await PreviewFrame.image(in: clip.asset, at: expected[2])
        XCTAssertEqual(preview.width, 160)
        XCTAssertEqual(preview.height, 96)

        let decoder = try VideoDecoder(asset: clip.asset, track: clip.track, start: expected[2])
        var decoded: [CMTime] = []
        while let frame = try autoreleasepool(invoking: { try decoder.next() }) {
            if CMTimeCompare(frame.pts, expected[2]) >= 0 {
                decoded.append(frame.pts)
            }
        }
        XCTAssertEqual(decoded, Array(expected.dropFirst(2)))
        XCTAssertEqual(try Data(contentsOf: clip.asset.url), originalBytes)
        XCTAssertEqual(try Data(contentsOf: source), originalBytes)
    }

    func testStagedVideoOpensAfterProviderRemovesItsFile() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let fixture = try fixtureURL()
        let deliveredFile = directory.appendingPathComponent("Selected Video.mp4")
        try FileManager.default.copyItem(at: fixture, to: deliveredFile)
        var staged: MediaImport.StagedVideo? = try MediaImport.stage(deliveredFile)
        let stagedURL = try XCTUnwrap(staged).url
        try FileManager.default.removeItem(at: deliveredFile)

        let clip = try await MediaImport.open(XCTUnwrap(staged))
        staged = nil

        XCTAssertEqual(clip.asset.url, stagedURL)
        XCTAssertEqual(clip.metadata.fileName, "Selected Video.mp4")
        XCTAssertEqual(clip.frames.timestamps.count, 7)
        XCTAssertEqual(try Data(contentsOf: clip.asset.url), try Data(contentsOf: fixture))
    }

    private func fixtureURL() throws -> URL {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle(for: Self.self)
        #endif
        return try XCTUnwrap(bundle.url(forResource: "uneven-pts", withExtension: "mp4"))
    }
}
