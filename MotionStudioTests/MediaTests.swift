import AVFoundation
import XCTest
@testable import MotionStudio

final class MediaTests: XCTestCase {
    func testAVCHigh422SequenceReportsBothEightAndTenBitDepth() {
        let eight = Data([0x67, 0x7a, 0, 11, 0xbc, 0xd9, 0x42, 0x8d, 0xb0])
        let ten = Data([0x67, 0x7a, 0, 11, 0xb6, 0xcd, 0x94, 0x28, 0xdb])
        XCTAssertEqual(VideoFormat.h264SPSBitDepth(eight), 8)
        XCTAssertEqual(VideoFormat.h264SPSBitDepth(ten), 10)
        XCTAssertNil(VideoFormat.h264SPSBitDepth(ten.prefix(4)))
    }
    func testCSVPreservesRationalPTSQuotedFilenameAndMissingValues() throws {
        let metadata = VideoMetadata(
            fileName: "실험, \"A\".mov", width: 6000, height: 4000, displayWidth: 6000, displayHeight: 4000,
            durationSeconds: 1, nominalFrameRate: nil, codec: "hvc1", bitsPerComponent: 8,
            colorPrimaries: nil, transferFunction: nil, yCbCrMatrix: nil, hasAudio: true
        )
        let result = TrackingResult(source: metadata, termination: .targetLost, samples: [
            TrackSample(frameIndex: 7, presentationTime: MediaTimestamp(CMTime(value: 1001, timescale: 30000)),
                        state: .seed, bounds: PixelRect(CGRect(x: 12.5, y: 23, width: 3, height: 4)), confidence: nil),
            TrackSample(frameIndex: 8, presentationTime: MediaTimestamp(CMTime(value: 1733, timescale: 30000)),
                        state: .lost, bounds: nil, confidence: 0.25)
        ])
        let document = try TrackingDocument(result, format: .csv)
        XCTAssertEqual(document.contentType, .commaSeparatedText)
        let lines = try XCTUnwrap(String(data: document.data, encoding: .utf8)).components(separatedBy: "\r\n")
        XCTAssertEqual(lines.count, 4)
        XCTAssertTrue(lines[0].contains("pts_value,pts_timescale,pts_epoch"))
        XCTAssertEqual(lines[1], #"1,encodedPixelsTopLeft,"실험, ""A"".mov",6000,4000,7,1001,30000,0,seed,12.5,23.0,3.0,4.0,,targetLost"#)
        XCTAssertEqual(lines[2], #"1,encodedPixelsTopLeft,"실험, ""A"".mov",6000,4000,8,1733,30000,0,lost,,,,,0.25,targetLost"#)
    }

    func testFrameIndexSortsDecodeOrderAndPreservesUnevenPresentationTimes() throws {
        let times = [0, 20, 47, 61].map { CMTime(value: Int64($0), timescale: 600) }
        let index = try FrameIndex([times[0], times[2], times[1], times[3]])

        XCTAssertEqual(index.timestamps, times)
        XCTAssertEqual(index.index(atOrBefore: CMTime(value: 21, timescale: 600)), 1)
        XCTAssertEqual(index.index(atOrBefore: times[2]), 2)
        XCTAssertEqual(index.index(atOrBefore: CMTime(value: 200, timescale: 600)), 3)
    }

    func testDuplicateOrInvalidPTSReportsUnsupportedTiming() {
        XCTAssertThrowsError(try FrameIndex([.zero, CMTime(value: 0, timescale: 600)]))
        XCTAssertThrowsError(try FrameIndex([.indefinite]))
        XCTAssertThrowsError(try FrameIndex([]))
    }

    func testPortraitPreviewMapsToEncodedPixelsAndBack() throws {
        let geometry = try VideoGeometry(
            encodedSize: CGSize(width: 1920, height: 1080),
            preferredTransform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)
        )
        let region = CGRect(x: 0.25, y: 0.125, width: 0.25, height: 0.25)
        let source = geometry.sourcePixels(fromVisionRect: geometry.visionRect(fromDisplayRect: region))

        XCTAssertEqual(geometry.displaySize, CGSize(width: 1080, height: 1920))
        XCTAssertEqual(source.minX, 240, accuracy: 0.0001)
        XCTAssertEqual(source.minY, 540, accuracy: 0.0001)
        XCTAssertEqual(source.width, 480, accuracy: 0.0001)
        XCTAssertEqual(source.height, 270, accuracy: 0.0001)

        let preview = geometry.displayRect(fromSourcePixels: source)
        XCTAssertEqual(preview.minX, region.minX, accuracy: 0.0001)
        XCTAssertEqual(preview.minY, region.minY, accuracy: 0.0001)
        XCTAssertEqual(preview.width, region.width, accuracy: 0.0001)
        XCTAssertEqual(preview.height, region.height, accuracy: 0.0001)
    }

    func testMirroredPreviewMapsIntoOriginalRaster() throws {
        let geometry = try VideoGeometry(
            encodedSize: CGSize(width: 640, height: 480),
            preferredTransform: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 640, ty: 0)
        )
        let vision = geometry.visionRect(fromDisplayRect: CGRect(x: 0.125, y: 0.25, width: 0.25, height: 0.25))
        let source = geometry.sourcePixels(fromVisionRect: vision)
        XCTAssertEqual(source.minX, 400, accuracy: 0.0001)
        XCTAssertEqual(source.minY, 120, accuracy: 0.0001)
        XCTAssertEqual(source.width, 160, accuracy: 0.0001)
        XCTAssertEqual(source.height, 120, accuracy: 0.0001)
    }

    func testJSONUsesRationalPTSAndMarksLostFrameWithoutGeometry() throws {
        let metadata = VideoMetadata(
            fileName: "clip.mov", width: 6000, height: 4000, displayWidth: 6000, displayHeight: 4000,
            durationSeconds: 1, nominalFrameRate: nil, codec: "hvc1", bitsPerComponent: 10,
            colorPrimaries: nil, transferFunction: nil, yCbCrMatrix: nil, hasAudio: true
        )
        let timestamp = CMTime(value: 1001, timescale: 30000)
        let result = TrackingResult(source: metadata, termination: .targetLost, samples: [
            TrackSample(frameIndex: 7, presentationTime: MediaTimestamp(timestamp), state: .lost, bounds: nil, confidence: 0.12)
        ])
        let data = try TrackingDocument(result).data
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(root["schemaVersion"] as? Int, 1)
        XCTAssertEqual(root["coordinateSpace"] as? String, "encodedPixelsTopLeft")
        XCTAssertEqual(root["termination"] as? String, "targetLost")
        let samples = try XCTUnwrap(root["samples"] as? [[String: Any]])
        let sample = try XCTUnwrap(samples.first)
        let timing = try XCTUnwrap(sample["presentationTime"] as? [String: Int])
        XCTAssertEqual(timing, ["value": 1001, "timescale": 30000, "epoch": 0])
        XCTAssertEqual(sample["frameIndex"] as? Int, 7)
        XCTAssertEqual(sample["state"] as? String, "lost")
        XCTAssertNil(sample["bounds"])
    }
}
