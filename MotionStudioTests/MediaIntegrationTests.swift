import AVFoundation
import XCTest
@testable import MotionStudio

final class MediaIntegrationTests: XCTestCase {
    func testImportPreviewAndDecodeKeepSourcePresentationTimes() async throws {
        let source = try fixtureURL(named: "uneven-pts")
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

        let fixture = try fixtureURL(named: "uneven-pts")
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

    func testTrackingFollowsMovingSubjectFromSelectedFrame() async throws {
        let clip = try await MediaImport.open(fixtureURL(named: "moving-subject"))
        let start = 3
        let selection = CGRect(x: 70.0 / 256, y: 48.0 / 160, width: 64.0 / 256, height: 64.0 / 160)
        let result = try await TrackingEngine.track(clip: clip, startFrame: start, displayRegion: selection) { _ in }

        XCTAssertEqual(result.termination, .endOfClip)
        XCTAssertEqual(result.samples.map(\.presentationTime), clip.frames.timestamps.dropFirst(start).map(MediaTimestamp.init))
        let first = try XCTUnwrap(result.samples.first?.bounds)
        let last = try XCTUnwrap(result.samples.last?.bounds)
        XCTAssertEqual(last.rect.midX - first.rect.midX, 24, accuracy: 8)
        XCTAssertEqual(last.rect.midY, first.rect.midY, accuracy: 8)

        let correctionFrame = 8
        let manual = CGRect(x: 80.0 / 256, y: 48.0 / 160, width: 64.0 / 256, height: 64.0 / 160)
        let suffix = try await TrackingEngine.track(clip: clip, startFrame: correctionFrame, displayRegion: manual) { _ in }
        let corrected = result.replacingSuffix(with: suffix)
        XCTAssertEqual(corrected.samples.filter { $0.frameIndex < correctionFrame },
                       result.samples.filter { $0.frameIndex < correctionFrame })
        XCTAssertEqual(corrected.sample(at: correctionFrame)?.state, .seed)
        XCTAssertEqual(corrected.sample(at: correctionFrame)?.bounds?.x ?? 0, 80, accuracy: 0.01)
        XCTAssertEqual(corrected.samples.last?.frameIndex, clip.frames.timestamps.count - 1)
    }

    func testApproachBalanceUsesGrowthMeasuredByTracking() async throws {
        let clip = try await MediaImport.open(fixtureURL(named: "approaching-subject"))
        let selection = CGRect(x: 104.0 / 256, y: 56.0 / 160, width: 48.0 / 256, height: 48.0 / 160)
        let result = try await TrackingEngine.track(clip: clip, startFrame: 0, displayRegion: selection) { _ in }
        let preview = try await TrackingPreview.prepare(result: result, geometry: clip.geometry)

        XCTAssertTrue(preview.canBalanceApproach, "Tracked widths: \(result.samples.compactMap { $0.bounds?.width })")
        let slow = preview.playbackRate(at: CMTime(value: 1, timescale: 2), strength: 1)
        let fast = preview.playbackRate(at: CMTime(value: 3, timescale: 2), strength: 1)
        XCTAssertGreaterThan(slow, fast)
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
