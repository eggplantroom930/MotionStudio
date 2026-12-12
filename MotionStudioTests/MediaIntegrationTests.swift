import AVFoundation
import CoreVideo
import XCTest
@testable import MotionStudio

final class MediaIntegrationTests: XCTestCase {
    func testMultipleOriginalsAreCopiedAndRestoredForTheSelectedCut() async throws {
        let primaryURL = try fixtureURL(named: "uneven-pts")
        let secondaryURL = try fixtureURL(named: "xvycc-5994")
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let primary = try await MediaImport.open(primaryURL)
        let secondary = try await MediaImport.open(secondaryURL)
        let store = ProjectStore(root: root)
        let project = try await store.create(source: primary.source.url, snapshot: ProjectSnapshot())
        let record = TimelineSource(clip: secondary)
        let target = try await store.addMedia(id: project.id, source: secondary.source.url, media: record)
        let leftRange = ClipTrim(first: 1, last: 3)
        let rightRange = ClipTrim(first: 12, last: 22)
        let left = CutSegment(bounds: .entire(primary.frames), trim: leftRange, duration: MediaTimestamp(leftRange.timeRange(in: primary).duration))
        let right = CutSegment(bounds: .entire(secondary.frames), trim: rightRange, sourceID: record.id,
                               duration: MediaTimestamp(rightRange.timeRange(in: secondary).duration))
        var snapshot = ProjectSnapshot(frameIndex: 12, activeCutID: right.id, media: [record], primaryMedia: TimelineSource(clip: primary))
        snapshot.edits.cuts = [right, left]
        snapshot.edits.timelineEnabled = true
        _ = try await store.save(id: project.id, snapshot: snapshot)
        let (_, restored, original) = try await store.load(id: project.id)
        XCTAssertEqual(restored, snapshot)
        XCTAssertEqual(try Data(contentsOf: original), try Data(contentsOf: primaryURL))
        XCTAssertEqual(try Data(contentsOf: target), try Data(contentsOf: secondaryURL))
        let resolver = try XCTUnwrap(restored.media?.first { $0.id == restored.edits.cuts?.first?.sourceID })
        let resolvedURL = try await store.sourceURL(id: project.id, media: resolver)
        let reopened = try await MediaImport.openProjectMedia(resolvedURL)
        XCTAssertEqual(reopened.frames.timestamps, secondary.frames.timestamps)
    }

    func testSixKAnalysisFrameUsesBoundedAspectPreservingProxy() throws {
        var source: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(nil, 6000, 4000, kCVPixelFormatType_32BGRA, nil, &source), kCVReturnSuccess)
        let proxy = try AnalysisProxy(sourceSize: CGSize(width: 6000, height: 4000), longestEdge: 768)
        let scaled = try proxy.makeFrame(from: XCTUnwrap(source))
        XCTAssertEqual(CVPixelBufferGetWidth(scaled), 768)
        XCTAssertEqual(CVPixelBufferGetHeight(scaled), 512)
    }

    func testExplicitResolutionAndCadenceProduceSelectedRasterAndConstantPTS() async throws {
        let clip = try await MediaImport.open(fixtureURL(named: "uneven-pts"))
        let output = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: output) }
        let look = VideoPhotoExport.Appearance(plates: nil, cover: .mosaic, resolution: .hd, cadence: .fps25)
        try await VideoPhotoExport.render(clip: clip, appearance: look, colorPolicy: .rec709, to: output)
        let movie = try await MediaImport.open(output)
        XCTAssertEqual(movie.geometry.displaySize, CGSize(width: 1920, height: 1080))
        XCTAssertTrue(zip(movie.frames.timestamps, movie.frames.timestamps.dropFirst()).allSatisfy {
            CMTimeSubtract($0.1, $0.0) == CMTime(value: 1, timescale: 25)
        })
    }

    func testPNGSequenceVerifiesRenderedRGBAndOriginalTimestamps() async throws {
        let clip = try await MediaImport.open(fixtureURL(named: "uneven-pts"))
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await PNGFrameExport.render(clip: clip, appearance: .init(plates: nil, cover: .mosaic), trim: ClipTrim(first: 1, last: 2),
                                        colorPolicy: .rec709, to: directory) { _ in }
        let manifest = try JSONDecoder().decode([PNGFrameExport.Frame].self, from: Data(contentsOf: directory.appending(path: "timestamps.json")))
        XCTAssertEqual(manifest.map(\.sourceTime), clip.frames.timestamps[1...2].map(MediaTimestamp.init))
        XCTAssertEqual(manifest.map { $0.editedTime.time }, [0, 2].map { CMTime(value: $0, timescale: 30) })
        XCTAssertTrue(manifest.allSatisfy { FileManager.default.fileExists(atPath: directory.appending(path: $0.file).path) })
    }

    func testSequenceOrderingRippleAndCopyKeepSourceOwnershipAndDurations() throws {
        let source = UUID()
        let range = ClipTrim(first: 2, last: 8)
        let left = CutSegment(bounds: range, trim: range, duration: MediaTimestamp(CMTime(value: 7, timescale: 30)))
        let right = CutSegment(bounds: range, trim: range, sourceID: source, duration: MediaTimestamp(CMTime(value: 7, timescale: 60)))
        let normal = EditSequence(cuts: [left, right])
        var sequence = normal
        let duplicate = try XCTUnwrap(sequence.duplicate(right.id))
        sequence.move(duplicate, before: left.id)
        XCTAssertEqual(sequence.cuts.map(\.id), [duplicate, left.id, right.id])
        XCTAssertEqual(sequence.placements[1].start, CMTime(value: 7, timescale: 60))
        XCTAssertEqual(sequence.cuts[0].sourceID, source)
        sequence.remove(left.id, ripple: false)
        XCTAssertEqual(sequence.placements[1].start, CMTime(value: 21, timescale: 60))
        sequence = normal
        sequence.remove(left.id, ripple: true)
        XCTAssertEqual(sequence.placements[0].start, .zero)
        XCTAssertEqual(sequence.duration, CMTime(value: 7, timescale: 60))
        sequence = normal
        sequence.remove(right.id, ripple: false)
        XCTAssertEqual(sequence.duration, normal.duration)
    }

    func testSequenceExportsReorderedVFRRangesAndTracksExactPresentationTimes() async throws {
        let clip = try await MediaImport.open(fixtureURL(named: "uneven-pts"))
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: file) }
        let first = ClipTrim(first: 4, last: 5)
        let second = ClipTrim(first: 0, last: 1)
        let ranges = [first, second].map { trim in
            SequenceMovieExport.Segment(url: clip.asset.url, range: trim.timeRange(in: clip),
                                        frameTimes: Array(clip.frames.timestamps[trim.indices(in: clip.frames)]))
        }
        try await SequenceMovieExport.assemble(ranges, to: file)
        let joined = try await MediaImport.open(file)
        XCTAssertEqual(joined.frames.timestamps, [0, 1, 2, 3].map { CMTime(value: $0, timescale: 30) })
        XCTAssertEqual(joined.geometry.displaySize, clip.geometry.displaySize)
    }

    func testSequenceExportKeepsAudioAcrossCut() async throws {
        let clip = try await MediaImport.open(fixtureURL(named: "xvycc-5994"))
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: file) }
        let parts = [ClipTrim(first: 0, last: 19), ClipTrim(first: 36, last: 55)]
        let sources = parts.map {
            SequenceMovieExport.Segment(url: clip.asset.url, range: $0.timeRange(in: clip),
                                        frameTimes: Array(clip.frames.timestamps[$0.indices(in: clip.frames)]))
        }
        try await SequenceMovieExport.assemble(sources, to: file)
        let joined = try await MediaImport.open(file)
        XCTAssertTrue(joined.metadata.hasAudio)
        XCTAssertEqual(joined.frames.timestamps.count, 40)
    }

    func testSplitCutsKeepIndependentTargetsAndExportTheirOwnSourceFrames() async throws {
        let source = try fixtureURL(named: "uneven-pts")
        let original = try Data(contentsOf: source)
        let clip = try await MediaImport.open(source)
        let projectDirectory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: projectDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: projectDirectory) }
        let bounds = CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.4)
        let diamond = SubjectSelection(shape: .diamond, bounds: bounds)
        let ellipse = SubjectSelection(shape: .ellipse, bounds: bounds)
        let whole = CutSegment(bounds: .entire(clip.frames), trim: ClipTrim(first: 1, last: 5),
                               cinematic: .init(target: .init(frameIndex: 1, selection: diamond)))
        XCTAssertNil(whole.split(before: 1))
        XCTAssertNil(whole.split(before: 6))
        var (left, right) = try XCTUnwrap(whole.split(before: 3))
        XCTAssertEqual(left.trim, ClipTrim(first: 1, last: 2))
        XCTAssertEqual(right.trim, ClipTrim(first: 3, last: 5))
        XCTAssertEqual(left.trim.timeRange(in: clip).end, right.trim.timeRange(in: clip).start)
        XCTAssertEqual(left.trim.setting(.end, to: 5, in: clip.frames, within: left.bounds), left.trim)
        XCTAssertEqual(right.trim.setting(.start, to: 0, in: clip.frames, within: right.bounds), right.trim)
        XCTAssertEqual(left.cinematic.target?.selection, diamond)
        XCTAssertNil(right.cinematic.target)
        left.cinematic.speedEnabled = false
        right.cinematic.target = .init(frameIndex: 3, selection: ellipse)

        let store = ProjectStore(root: projectDirectory.appending(path: "projects"))
        var snapshot = ProjectSnapshot(frameIndex: 3, activeCutID: right.id)
        snapshot.edits.cuts = [left, right]
        let project = try await store.create(source: source, snapshot: snapshot)
        let (_, restored, retained) = try await store.load(id: project.id)
        XCTAssertEqual(restored, snapshot)
        XCTAssertEqual(try Data(contentsOf: retained), original)

        for (number, cut) in [left, right].enumerated() {
            let output = projectDirectory.appending(path: "Cut-\(number + 1).mov")
            try await VideoPhotoExport.render(clip: clip, appearance: .init(plates: nil, cover: .mosaic), trim: cut.trim, to: output)
            let saved = try await MediaImport.open(output)
            let sourceTimes = clip.frames.timestamps[cut.trim.indices(in: clip.frames)]
            let expected = sourceTimes.map { CMTimeSubtract($0, sourceTimes[sourceTimes.startIndex]) }
            XCTAssertEqual(saved.frames.timestamps.map { CMTimeSubtract($0, saved.frames.timestamps[0]) }, expected)
            XCTAssertEqual(saved.geometry.displaySize, clip.geometry.displaySize)
        }
        XCTAssertEqual(try Data(contentsOf: source), original)
    }

    func testTrimIncludesBothBoundaryFramesAndKeepsUnevenTiming() async throws {
        let source = try fixtureURL(named: "uneven-pts")
        let original = try Data(contentsOf: source)
        let clip = try await MediaImport.open(source)
        let out = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: out) }
        let trim = ClipTrim.entire(clip.frames)
            .setting(.start, to: 1, in: clip.frames)
            .setting(.end, to: 4, in: clip.frames)
        try await VideoPhotoExport.render(clip: clip, appearance: .init(plates: nil, cover: .mosaic), trim: trim, to: out)
        let edited = try await MediaImport.open(out)
        let relative = edited.frames.timestamps.map { CMTimeSubtract($0, edited.frames.timestamps[0]) }
        XCTAssertEqual(relative, [0, 2, 3, 7].map { CMTime(value: $0, timescale: 30) })
        XCTAssertEqual(edited.geometry.displaySize, clip.geometry.displaySize)
        XCTAssertEqual(try Data(contentsOf: source), original)
    }

    func testPrecisionTrimBoundsClampIndependentlyAndCanKeepOneFrame() async throws {
        let clip = try await MediaImport.open(fixtureURL(named: "uneven-pts"))
        let full = ClipTrim.entire(clip.frames)
        let fromThird = full.setting(.start, to: 2, in: clip.frames)
        XCTAssertEqual(fromThird.allowedFrames(for: .end, in: clip.frames), 2...6)
        let one = fromThird.setting(.end, to: 1, in: clip.frames)
        XCTAssertEqual(one.indices(in: clip.frames), 2...2)
        XCTAssertEqual(one.allowedFrames(for: .start, in: clip.frames), 0...2)
        XCTAssertEqual(one.setting(.start, to: 6, in: clip.frames), one)
        XCTAssertEqual(one.setting(.start, to: -5, in: clip.frames), ClipTrim(first: 0, last: 2))
        XCTAssertEqual(one.setting(.end, to: 21, in: clip.frames), fromThird)
        XCTAssertEqual(one.timeRange(in: clip).duration, CMTime(value: 1, timescale: 30))

        let output = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: output) }
        try await VideoPhotoExport.render(clip: clip, appearance: .init(plates: nil, cover: .mosaic), trim: one, to: output)
        let edited = try await MediaImport.open(output)
        XCTAssertEqual(edited.frames.timestamps.count, 1)
    }

    func testXVYCC5994SupportsExplicitRec709ExportAndKeepsFrameTimes() async throws {
        let clip = try await MediaImport.open(fixtureURL(named: "xvycc-5994"))
        XCTAssertTrue(VideoFormat.isXVYCCTransfer(clip.metadata.transferFunction), "\(clip.metadata.transferFunction ?? "nil")")
        XCTAssertEqual(clip.metadata.bitsPerComponent, 8)
        XCTAssertEqual(clip.frames.timestamps.count, 96)
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: output) }
        let appearance = VideoPhotoExport.Appearance(plates: nil, cover: .mosaic, zoom: 1.05)
        do {
            try await VideoPhotoExport.render(clip: clip, appearance: appearance, to: output)
            XCTFail("An explicit color conversion is required for edited xvYCC")
        } catch VideoPhotoExport.ExportError.rec709Required {
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        }
        try await VideoPhotoExport.render(clip: clip, appearance: appearance, colorPolicy: .rec709, to: output)
        let edited = try await MediaImport.open(output)
        XCTAssertEqual(edited.metadata.transferFunction, kCVImageBufferTransferFunction_ITU_R_709_2 as String)
        XCTAssertTrue(edited.metadata.hasAudio)
        XCTAssertEqual(edited.frames.timestamps, clip.frames.timestamps)
    }

    func testMP4ExportKeepsRasterAudioAndFrameTimes() async throws {
        let clip = try await MediaImport.open(fixtureURL(named: "xvycc-5994"))
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: output) }
        let appearance = VideoPhotoExport.Appearance(plates: nil, cover: .mosaic, zoom: 1.15, edges: .fill)
        try await VideoPhotoExport.render(clip: clip, appearance: appearance, colorPolicy: .rec709,
                                          container: .mp4, to: output)
        let edited = try await MediaImport.open(output)
        XCTAssertEqual(edited.geometry.displaySize, clip.geometry.displaySize)
        XCTAssertEqual(edited.frames.timestamps, clip.frames.timestamps)
        XCTAssertTrue(edited.metadata.hasAudio)
    }

    func testRecentProjectKeepsSourceBytesAndRestoresPastEdits() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(root: root)
        let source = try fixtureURL(named: "uneven-pts")
        let first = ProjectSnapshot()
        let record = try await store.create(source: source, snapshot: first)
        var edited = first
        edited.edits.zoom = 1.4
        edited.edits.edges = .black
        edited.edits.selection = PixelRect(CGRect(x: 0.25, y: 0.2, width: 0.08, height: 0.15))
        edited.edits.trim = ClipTrim(first: 1, last: 5)
        edited.edits.shapedSelection = SubjectSelection(shape: .diamond, bounds: edited.edits.selection!.rect)
        edited.edits.selectionShape = .diamond
        edited.edits.cinematicTarget = .init(frameIndex: 2, selection: SubjectSelection(shape: .ellipse,
                                                                                       bounds: CGRect(x: 0.1, y: 0.5, width: 0.3, height: 0.4)))
        let updated = try await store.save(id: record.id, snapshot: edited)
        _ = try await store.rename(id: record.id, name: "  작업 사본  ")
        edited.frameIndex = 3
        let seeked = try await store.save(id: record.id, snapshot: edited)
        XCTAssertEqual(seeked.revisions, updated.revisions)

        let reopened = ProjectStore(root: root)
        let projects = try await reopened.recent()
        XCTAssertEqual(projects.first?.id, record.id)
        XCTAssertEqual(projects.first?.name, "작업 사본")
        let (_, latest, retained) = try await reopened.load(id: record.id)
        XCTAssertEqual(latest, edited)
        XCTAssertEqual(try Data(contentsOf: retained), try Data(contentsOf: source))
        let (_, previous, _) = try await reopened.load(id: record.id, revisionID: try XCTUnwrap(record.revisions.first?.id))
        XCTAssertEqual(previous, first)
        _ = try await MediaImport.openProjectMedia(retained)
        XCTAssertTrue(FileManager.default.fileExists(atPath: retained.path))
    }

    func testApproachSpeedExportRetimesFramesAndKeepsAudio() async throws {
        let clip = try await MediaImport.open(fixtureURL(named: "xvycc-5994"))
        let samples = clip.frames.timestamps.enumerated().map { index, time in
            let elapsed = time.seconds
            let growth = 0.14 * elapsed + 1.1 * max(0, elapsed - 0.66)
            let edge = CGFloat(24 * exp(growth))
            return TrackSample(frameIndex: index, presentationTime: MediaTimestamp(time),
                               state: index == 0 ? .seed : .tracked,
                               bounds: PixelRect(CGRect(x: 60, y: 48, width: edge, height: edge)), confidence: 1)
        }
        let tracking = TrackingResult(source: clip.metadata, termination: .endOfClip, samples: samples)
        let preview = try await TrackingPreview.prepare(result: tracking, geometry: clip.geometry)
        let appearance = VideoPhotoExport.Appearance(plates: nil, cover: .mosaic, tracking: preview, speedStrength: 1)
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: output) }
        try await VideoPhotoExport.render(clip: clip, appearance: appearance, colorPolicy: .rec709, to: output)
        let edited = try await MediaImport.open(output)
        XCTAssertTrue(edited.metadata.hasAudio)
        XCTAssertEqual(edited.frames.timestamps.count, clip.frames.timestamps.count)
        XCTAssertNotEqual(edited.frames.timestamps, clip.frames.timestamps)

        let trimmedOutput = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: trimmedOutput) }
        var cinematic = appearance
        cinematic.cinematicPlan = try CinematicPlan(requests: clip.frames.timestamps.map { time in
            .init(time: MediaTimestamp(time), translation: CGPoint(x: 0.025 * sin(time.seconds * 3), y: 0.018))
        }, displaySize: clip.geometry.displaySize)
        let trim = ClipTrim(first: 12, last: 74)
        try await VideoPhotoExport.render(clip: clip, appearance: cinematic, colorPolicy: .rec709, trim: trim, to: trimmedOutput)
        let trimmed = try await MediaImport.open(trimmedOutput)
        XCTAssertTrue(trimmed.metadata.hasAudio)
        XCTAssertEqual(trimmed.geometry.displaySize, clip.geometry.displaySize)
        XCTAssertEqual(trimmed.frames.timestamps.count, 63)
    }

    func testSDRHDAndUHDExportsKeepRasterAndCFRPresentationTimes() async throws {
        let cases = [
            (name: "cfr-1080p30", width: 1920, height: 1080, fps: 30),
            (name: "cfr-uhd30", width: 3840, height: 2160, fps: 30),
            (name: "cfr-uhd60", width: 3840, height: 2160, fps: 60)
        ]
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        for fixture in cases {
            let clip = try await MediaImport.open(fixtureURL(named: fixture.name))
            XCTAssertEqual(clip.metadata.width, fixture.width, fixture.name)
            XCTAssertEqual(clip.metadata.height, fixture.height, fixture.name)
            XCTAssertEqual(clip.metadata.bitsPerComponent, 8, fixture.name)
            XCTAssertEqual(clip.metadata.colorPrimaries, kCMFormatDescriptionColorPrimaries_ITU_R_709_2 as String)
            XCTAssertEqual(clip.frames.timestamps, (0..<8).map { CMTime(value: Int64($0), timescale: Int32(fixture.fps)) })
            let output = directory.appendingPathComponent(fixture.name + ".mov")
            try await VideoPhotoExport.render(clip: clip, appearance: .init(plates: nil, cover: .mosaic, zoom: 1.05), to: output)
        }
    }

    func testMain10SDRAndHLGRequireConsentAndExportToRec709() async throws {
        for fixture in ["main10-sdr", "main10-hlg"] {
            let clip = try await MediaImport.open(fixtureURL(named: fixture))
            let formats = try await clip.track.load(.formatDescriptions)
            let format = VideoFormat(try XCTUnwrap(formats.first))
            XCTAssertEqual(clip.metadata.bitsPerComponent, 10, fixture)
            XCTAssertEqual(format.isHDR, fixture == "main10-hlg", fixture)

            let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
            defer { try? FileManager.default.removeItem(at: output) }
            let appearance = VideoPhotoExport.Appearance(plates: nil, cover: .mosaic, zoom: 1.05)
            do {
                try await VideoPhotoExport.render(clip: clip, appearance: appearance, to: output)
                XCTFail("Edited export should require conversion consent for \(fixture)")
            } catch let VideoPhotoExport.ExportError.colorConversionRequired(depth, hdr) {
                XCTAssertEqual(depth, 10)
                XCTAssertEqual(hdr, fixture == "main10-hlg")
                XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
            }
            try await VideoPhotoExport.render(clip: clip, appearance: appearance, colorPolicy: .rec709, to: output)
            let edited = try await MediaImport.open(output)
            XCTAssertEqual(edited.metadata.bitsPerComponent, 8)
            XCTAssertEqual(edited.metadata.isHDR, false)
            XCTAssertEqual(edited.geometry.displaySize, clip.geometry.displaySize)
            XCTAssertEqual(edited.frames.timestamps, clip.frames.timestamps)
        }
    }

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
