#if MOTIONSTUDIO_OPENCV
import AVFoundation
import Darwin
import XCTest
@testable import MotionStudio

final class OpenCVTrackingTests: XCTestCase {
    private let seedRegion = CGRect(x: 76.0 / 320, y: 50.0 / 208, width: 92.0 / 320, height: 76.0 / 208)

    #if MOTIONSTUDIO_AI
    func testBundledCoTracker3() async throws { try await checkPointTracker(.coTracker3) }
    func testBundledStandardTAPIR() async throws { try await checkPointTracker(.tapirStandard) }
    func testBundledBootsTAPIR() async throws { try await checkPointTracker(.tapir) }
    func testBundledOnlineBootsTAPIR() async throws { try await checkPointTracker(.tapirOnlineBoots) }
    func testBundledLongCoTracker3() async throws { try await checkPointTracker(.coTracker3Long, end: 24) }
    func testBundledRAFTSmall() async throws { try await checkFlowTracker(.raftSmall) }
    func testBundledRAFTLarge() async throws { try await checkFlowTracker(.raftLarge) }

    private func checkPointTracker(_ engine: CinematicTracker, end: Int = 12) async throws {
        executionTimeAllowance = 180
        guard engine.modelURL != nil else { throw XCTSkip("This build did not package \(engine.title).") }
        let clip = try await openFixture("opencv-motion")
        let selection = SubjectSelection(shape: .rectangle, bounds: seedRegion)
        let result = try await AIPointTrackingEngine.track(clip: clip, frames: 0...end, selection: selection,
                                                           engine: engine, timeLimit: 120) { _ in }
        XCTAssertEqual(result.samples.map(\.presentationTime), clip.frames.timestamps.prefix(end + 1).map(MediaTimestamp.init))
        let tracked = result.samples.filter { $0.state == .tracked }.count
        if engine == .coTracker3Long {
            XCTAssertGreaterThanOrEqual(tracked, 22, engine.title)
            let last = try XCTUnwrap(result.samples.last?.bounds?.rect)
            let expectedX = 122 + Double(end) * 1.35
            let expectedY = 88 + Double(end) * 0.73
            XCTAssertLessThan(hypot(last.midX - expectedX, last.midY - expectedY), 2.5)
        } else {
            XCTAssertGreaterThanOrEqual(tracked, end * 3 / 4, engine.title)
        }
    }

    private func checkFlowTracker(_ engine: CinematicTracker) async throws {
        executionTimeAllowance = 180
        guard engine.modelURL != nil else { throw XCTSkip("This build did not package \(engine.title).") }
        let clip = try await openFixture("opencv-motion")
        let selection = SubjectSelection(shape: .rectangle, bounds: seedRegion)
        let started = ContinuousClock.now
        let (result, used) = try await CinematicTracker.analyze(clip: clip, start: 0, end: 4, selection: selection,
                                                               requested: engine) { _, _ in }
        XCTAssertEqual(used, engine)
        XCTAssertEqual(result.samples.map(\.presentationTime), clip.frames.timestamps.prefix(5).map(MediaTimestamp.init))
        XCTAssertEqual(result.samples.dropFirst().filter { $0.state == .tracked }.count, 4)
        let seed = try XCTUnwrap(result.samples.first?.bounds?.rect)
        let last = try XCTUnwrap(result.samples.last?.bounds?.rect)
        let error = hypot(last.midX - seed.midX - 4 * 1.35, last.midY - seed.midY - 4 * 0.73)
        XCTAssertLessThan(error, 3.5, engine.title)
        print("\(used.title) · four decoded frame pairs · \(started.duration(to: .now))")
    }
    #endif

    private struct Measurement: Codable {
        let engine: String
        let expectedFrames: Int
        let trackedFrames: Int
        let lastTrackedFrame: Int?
        let centerRMSPixels: Double?
        let finalCenterErrorPixels: Double?
        let rotationRMSDegrees: Double?
        let scaleRMSPercent: Double?
        let millisecondsPerProcessedFrame: Double
    }

    func testVisionAndOpenCVOnIdenticalMotion() async throws {
        let clip = try await openFixture("opencv-motion")
        XCTAssertEqual(clip.frames.timestamps.count, 26)
        var measurements: [Measurement] = []

        for mode in TrackingMode.available {
            let start = DispatchTime.now()
            let result = try await TrackingEngine.track(clip: clip, startFrame: 0, displayRegion: seedRegion, mode: mode) { _ in }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
            let metrics = measure(mode: mode, result: result, expected: clip.frames.timestamps.count - 1, elapsed: elapsed)
            measurements.append(metrics)
            print("MotionStudio tracking benchmark: \(metrics)")

            if mode != .vision {
                XCTAssertEqual(result.termination, .endOfClip, mode.title)
                XCTAssertEqual(metrics.trackedFrames, metrics.expectedFrames, mode.title)
                XCTAssertLessThan(try XCTUnwrap(metrics.centerRMSPixels), 3, mode.title)
                XCTAssertLessThan(try XCTUnwrap(metrics.rotationRMSDegrees), 3, mode.title)
                XCTAssertLessThan(try XCTUnwrap(metrics.scaleRMSPercent), 5, mode.title)
                XCTAssertEqual(result.samples.map(\.presentationTime), clip.frames.timestamps.map(MediaTimestamp.init))
                XCTAssertTrue(result.samples.dropFirst().allSatisfy { $0.motion?.corners.count == 4 })
            }
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        struct Report: Encodable {
            let fixture: String
            let platform: String
            let processPeakResidentBytes: Int64
            let engines: [Measurement]
        }
        let report = try encoder.encode(Report(
            fixture: "opencv-motion", platform: ProcessInfo.processInfo.operatingSystemVersionString,
            processPeakResidentBytes: Int64(usage.ru_maxrss), engines: measurements
        ))
        if let path = ProcessInfo.processInfo.environment["MOTIONSTUDIO_BENCHMARK_PATH"] {
            try report.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }

    func testOpenCVStopsAtFirstFullyOccludedFrame() async throws {
        let clip = try await openFixture("opencv-occlusion")
        for mode in [TrackingMode.opticalFlowFast, .opticalFlowAccurate, .opticalFlowPlanar] {
            let result = try await TrackingEngine.track(clip: clip, startFrame: 0, displayRegion: seedRegion, mode: mode) { _ in }
            XCTAssertEqual(result.termination, .targetLost, mode.title)
            XCTAssertEqual(result.samples.filter { $0.state == .tracked }.count, 12, mode.title)
            let lost = try XCTUnwrap(result.samples.last)
            XCTAssertEqual(lost.frameIndex, 13, mode.title)
            XCTAssertEqual(lost.state, .lost, mode.title)
            XCTAssertNil(lost.bounds, mode.title)
            XCTAssertEqual(lost.presentationTime, MediaTimestamp(clip.frames.timestamps[13]), mode.title)
        }
    }

    func testAutoRecoveryPreservesLostFramesAndRejoinsTheSameTarget() async throws {
        let clip = try await openFixture("opencv-occlusion")
        let modes = [TrackingMode.opticalFlowSpatial, .opticalFlowXFeat].filter { TrackingMode.available.contains($0) }
        for mode in modes {
            let paused = try await TrackingEngine.track(clip: clip, startFrame: 0, displayRegion: seedRegion,
                                                        mode: mode, autoRecover: false) { _ in }
            XCTAssertEqual(paused.samples.last?.frameIndex, 13, mode.title)
            XCTAssertEqual(paused.termination, .targetLost, mode.title)

            let recovered = try await TrackingEngine.track(clip: clip, startFrame: 0, displayRegion: seedRegion,
                                                           mode: mode, autoRecover: true) { _ in }
            XCTAssertEqual(recovered.termination, .endOfClip, mode.title)
            XCTAssertEqual(recovered.recoveredCount, 1, mode.title)
            XCTAssertEqual(recovered.samples.map(\.presentationTime), clip.frames.timestamps.map(MediaTimestamp.init), mode.title)
            for index in 13...15 { XCTAssertNil(recovered.sample(at: index)?.bounds, mode.title) }
            let finale = try XCTUnwrap(recovered.sample(at: 25)?.bounds, mode.title).rect
            XCTAssertEqual(finale.midX, 122 + 25 * 1.35, accuracy: 7, mode.title)
            XCTAssertEqual(finale.midY, 88 + 25 * 0.73, accuracy: 7, mode.title)
        }
    }

    func testCameraStabilizationReducesShakeWithoutStoppingThePan() async throws {
        let clip = try await openFixture("camera-shake")
        let motion = try await CameraStabilization.analyze(clip: clip) { _ in }
        XCTAssertEqual(motion.corrections.count, 60)
        let restored = (10...49).map { index -> CGPoint in
            let translation = motion.translation(at: clip.frames.timestamps[index], strength: 1, margin: 0, framing: .init())
            let sign: CGFloat = index.isMultiple(of: 2) ? 1 : -1
            return CGPoint(x: CGFloat(index) + 4 * sign + translation.dx * 288, y: 3 * sign + translation.dy * 160)
        }
        let error = restored.enumerated().map { offset, point in hypot(point.x - CGFloat(offset + 10), point.y) }
        XCTAssertLessThan(sqrt(error.map { $0 * $0 }.reduce(0, +) / CGFloat(error.count)), 2.75)
        XCTAssertEqual(try XCTUnwrap(restored.last).x - XCTUnwrap(restored.first).x, 39, accuracy: 3)
    }

    func testCinematicUsesTheSceneWhenNoSubjectIsSelected() async throws {
        let clip = try await openFixture("camera-shake")
        let (edit, tracking) = try await CinematicEdit.analyze(clip: clip, startFrame: 0, selection: nil, preview: nil, framing: .init()) { _, _ in }
        XCTAssertNil(tracking)
        XCTAssertEqual(edit.plan.keyframes.count, clip.frames.timestamps.count)
        let restored = (10...49).map { index -> CGPoint in
            let transform = edit.plan.transform(at: clip.frames.timestamps[index], zoomLimit: 1.2)
            let sign: CGFloat = index.isMultiple(of: 2) ? 1 : -1
            return CGPoint(x: 4 * sign + transform.translation.dx * 288, y: 3 * sign + transform.translation.dy * 160)
        }
        let meanSquare = restored.map { $0.x * $0.x + $0.y * $0.y }.reduce(0, +) / CGFloat(restored.count)
        XCTAssertLessThan(sqrt(meanSquare), 2.8)
    }

    func testCinematicTracksTheManualShapeFromTheChosenFrame() async throws {
        let clip = try await openFixture("opencv-motion")
        let shape = SubjectSelection(shape: .diamond, bounds: seedRegion)
        let target = CinematicEdit.Target(frameIndex: 2, selection: shape)
        let (edit, preview) = try await CinematicEdit.analyze(clip: clip, startFrame: target.frameIndex,
                                                            selection: target.selection, preview: nil, requireSubject: true,
                                                            framing: .init()) { _, _ in }
        XCTAssertNotNil(preview)
        XCTAssertEqual(edit.manualTarget, target)
        let seed = try XCTUnwrap(edit.subject?.samples.first)
        XCTAssertEqual(seed.frameIndex, target.frameIndex)
        XCTAssertEqual(seed.presentationTime, MediaTimestamp(clip.frames.timestamps[2]))
        XCTAssertEqual(seed.outline?.count, 4)
        XCTAssertEqual(try XCTUnwrap(seed.outline?.first).x, 122, accuracy: 0.001)
        XCTAssertEqual(edit.subject?.termination, .endOfClip)
        XCTAssertEqual(edit.plan.keyframes.count, clip.frames.timestamps.count)
    }

    func testCinematicAnalysisKeepsAbsoluteFrameTimesWithinOneCut() async throws {
        let clip = try await openFixture("opencv-motion")
        let frames = 2...14
        let shape = SubjectSelection(shape: .diamond, bounds: seedRegion)
        let (edit, preview) = try await CinematicEdit.analyze(clip: clip, startFrame: 2, selection: shape,
                                                            preview: nil, requireSubject: true, framing: .init(), frames: frames) { _, _ in }
        let tracking = try XCTUnwrap(edit.subject)
        XCTAssertNotNil(preview)
        XCTAssertEqual(tracking.samples.map(\.frameIndex), Array(frames))
        XCTAssertEqual(edit.plan.keyframes.map(\.time), clip.frames.timestamps[frames].map(MediaTimestamp.init))
    }

    func testOpenCVTracksTheSelectedDiamondAndExportsItsMovingOutline() async throws {
        let clip = try await openFixture("opencv-motion")
        let diamond = SubjectSelection(shape: .diamond, bounds: seedRegion)
        let result = try await TrackingEngine.track(clip: clip, startFrame: 0, displayRegion: diamond.bounds,
                                                   displayOutline: diamond.vertices, mode: .opticalFlowFast) { _ in }
        XCTAssertEqual(result.termination, .endOfClip)
        XCTAssertEqual(result.samples.count, clip.frames.timestamps.count)
        let seed = try XCTUnwrap(result.samples.first?.outline)
        let last = try XCTUnwrap(result.samples.last?.outline)
        XCTAssertEqual(seed.count, 4)
        XCTAssertEqual(last.count, 4)
        XCTAssertEqual(try XCTUnwrap(seed.first).x, 122, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(seed.first).y, 50, accuracy: 0.001)
        XCTAssertGreaterThan(last.map(\.x).reduce(0, +) / 4, 150)
        let preview = try await TrackingPreview.prepare(result: result, geometry: clip.geometry)
        XCTAssertEqual(preview.frame(at: clip.frames.timestamps[10], strength: 1)?.outline?.count, 4)
    }

    private func openFixture(_ name: String) async throws -> VideoClip {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle(for: Self.self)
        #endif
        let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: "mp4"))
        return try await MediaImport.open(url)
    }

    private func measure(mode: TrackingMode, result: TrackingResult, expected: Int, elapsed: Double) -> Measurement {
        let tracked = result.samples.filter { $0.state == .tracked }
        let positions = tracked.compactMap { sample -> Double? in
            guard let rect = sample.bounds?.rect else { return nil }
            let index = Double(sample.frameIndex)
            return hypot(rect.midX - (122 + index * 1.35), rect.midY - (88 + index * 0.73))
        }
        let rotations = tracked.compactMap { sample in
            sample.motion.map { $0.rotationDegrees - Double(sample.frameIndex) * 0.72 }
        }
        let scales = tracked.compactMap { sample in
            sample.motion.map { ($0.scale - (1 + Double(sample.frameIndex) * 0.009)) * 100 }
        }
        return Measurement(
            engine: mode.rawValue, expectedFrames: expected, trackedFrames: tracked.count,
            lastTrackedFrame: tracked.last?.frameIndex, centerRMSPixels: rms(positions),
            finalCenterErrorPixels: positions.last, rotationRMSDegrees: rms(rotations), scaleRMSPercent: rms(scales),
            millisecondsPerProcessedFrame: elapsed / Double(result.samples.count)
        )
    }

    private func rms(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        return sqrt(values.reduce(0) { $0 + $1 * $1 } / Double(values.count))
    }
}
#endif
