import AVFoundation
import XCTest
@testable import MotionStudio

final class MediaIntegrationTests: XCTestCase {
    func testImportPreviewAndDecodeKeepSourcePresentationTimes() async throws {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle(for: Self.self)
        #endif
        let source = try XCTUnwrap(bundle.url(forResource: "uneven-pts", withExtension: "mp4"))
        let originalBytes = try Data(contentsOf: source)
        let clip = try await MediaImport.open(source)
        defer { try? FileManager.default.removeItem(at: clip.directory) }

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
}
