import AVFoundation
import SwiftUI

@MainActor
final class EditorModel: ObservableObject {
    enum PointPicker: Equatable { case subject, start, end }

    struct CinematicSelectionDraft {
        var shape: SubjectShape
        var region: SubjectSelection?
    }

    @Published private(set) var clip: VideoClip?
    @Published private(set) var frameIndex = 0
    @Published private(set) var preview: CGImage?
    @Published private(set) var previewLoading = false
    @Published private(set) var previewError: String?
    @Published private(set) var subjectSelection: SubjectSelection?
    @Published private(set) var selectionShape: SubjectShape = .rectangle
    @Published private(set) var result: TrackingResult?
    @Published private(set) var trackingPreview: TrackingPreview?
    @Published private(set) var correctingFrame: Int?
    @Published private(set) var progress: TrackingProgress?
    @Published private(set) var plateProgress: TrackingProgress?
    @Published private(set) var plateMasks: PlateTrackResult?
    @Published var plateCover: PlateCover = .mosaic { didSet { scheduleProjectSave() } }
    @Published private(set) var isSavingMovie = false
    @Published private(set) var movieDelivery: MovieDelivery?
    @Published private(set) var isImporting = false
    @Published private(set) var isPlaying = false
    @Published var isSubjectLockEnabled = true { didSet { scheduleProjectSave() } }
    @Published var trackingMode: TrackingMode = .vision { didSet { scheduleProjectSave() } }
    @Published var subjectLockStrength = 1.0 { didSet { scheduleProjectSave() } }
    @Published var isApproachBalanceEnabled = false { didSet { scheduleProjectSave() } }
    @Published var approachBalanceStrength = 1.0 { didSet { scheduleProjectSave() } }
    @Published var previewZoom = 1.0 { didSet { scheduleProjectSave() } }
    @Published var stabilizationEdges: StabilizationEdges = .fill { didSet { scheduleProjectSave() } }
    @Published var framing = StabilizationFraming() { didSet { scheduleProjectSave() } }
    @Published private(set) var pointPicker: PointPicker?
    @Published private(set) var cameraMotion: CameraStabilization?
    @Published private(set) var cameraProgress: TrackingProgress?
    @Published private(set) var trim: ClipTrim?
    @Published private(set) var cinematic: CinematicEdit?
    @Published private(set) var cinematicTarget: CinematicEdit.Target?
    @Published private(set) var cinematicSelectionDraft: CinematicSelectionDraft?
    @Published private(set) var cinematicProgress: TrackingProgress?
    @Published private(set) var cinematicStage: CinematicEdit.Stage?
    @Published var isCinematicEnabled = false { didSet { scheduleProjectSave() } }
    @Published var cinematicZoomLimit = CinematicPlan.defaultLimit { didSet { scheduleProjectSave() } }
    @Published var cinematicSpeedEnabled = true { didSet { scheduleProjectSave() } }
    @Published private(set) var isSuggestingSubject = false
    @Published var isCameraStabilizationEnabled = false { didSet { scheduleProjectSave() } }
    @Published var cameraStrength = 1.0 { didSet { scheduleProjectSave() } }
    @Published private(set) var playbackRate: Float = 1
    @Published var errorMessage: String?
    @Published private(set) var status = "영상을 열어 시작하세요."
    @Published private(set) var currentProject: RecentProject?
    @Published private(set) var projects: [RecentProject] = []

    let player = AVPlayer()
    private var trackingTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var playbackTask: Task<Void, Never>?
    private var plateTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var projectSaveTask: Task<Void, Never>?
    private var cameraTask: Task<Void, Never>?
    private var cinematicTask: Task<Void, Never>?
    private var cinematicTracking: TrackingPreview?
    private let projectsStore = ProjectStore.shared
    private var applyingProject = false

    var isTracking: Bool { progress != nil }
    var isBusy: Bool {
        isTracking || isImporting || plateProgress != nil || cameraProgress != nil || cinematicProgress != nil || isSavingMovie || isSuggestingSubject
    }
    var canSelect: Bool { preview != nil && !isPlaying && !isBusy }
    var currentTime: CMTime? { clip?.frames.timestamps[frameIndex] }
    private var activeTrim: ClipTrim? { clip.map { trim ?? .entire($0.frames) } }
    var keptFrames: ClosedRange<Int> {
        guard let clip, let activeTrim else { return 0...0 }
        return activeTrim.indices(in: clip.frames)
    }
    var keptDuration: CMTime? {
        guard let clip, let activeTrim else { return nil }
        return activeTrim.timeRange(in: clip).duration
    }
    var selection: CGRect? { subjectSelection?.bounds }
    var selectionTrackingModes: [TrackingMode] {
        selectionShape == .rectangle ? TrackingMode.available : TrackingMode.available.filter { $0 != .vision }
    }

    var currentSample: TrackSample? { result?.sample(at: frameIndex) }
    var canPickCinematicTarget: Bool { clip != nil && !isBusy && isCinematicSeedFrame(frameIndex) }
    var canAnalyzeCinematicTarget: Bool { cinematicTarget.map { isCinematicSeedFrame($0.frameIndex) } ?? true }
    var activeCinematicPlan: CinematicPlan? { isCinematicEnabled ? cinematic?.plan : nil }
    var playbackSubject: TrackingPreview? { activeCinematicPlan == nil ? trackingPreview : cinematicTracking }
    var activeCameraMotion: CameraStabilization? { isCameraStabilizationEnabled && activeCinematicPlan == nil ? cameraMotion : nil }
    var effectiveLockStrength: Double { isSubjectLockEnabled && activeCameraMotion == nil && activeCinematicPlan == nil ? subjectLockStrength : 0 }
    var currentPreviewSpeed: Float { isPlaying ? playbackRate : (currentTime.map(approachRate(at:)) ?? 1) }
    var stabilizationViewport: StabilizationViewport {
        if activeCinematicPlan != nil { return .init(zoom: 1, edges: .black) }
        return .init(zoom: CGFloat(previewZoom), edges: stabilizationEdges)
    }
    var speedPreviewEnabled: Bool { activeCinematicPlan == nil ? isApproachBalanceEnabled : cinematicSpeedEnabled }
    var effectiveSpeedStrength: Double {
        guard speedPreviewEnabled, playbackSubject?.canBalanceApproach == true else { return 0 }
        return activeCinematicPlan == nil ? approachBalanceStrength : 1
    }
    var hasMovieEdits: Bool {
        trim != nil || activeCinematicPlan != nil || plateMasks?.hasDetections == true || previewZoom != 1 || effectiveSpeedStrength > 0
            || (trackingPreview != nil && effectiveLockStrength > 0) || (activeCameraMotion != nil && cameraStrength > 0)
    }
    var needsRec709ForMovie: Bool {
        guard let metadata = clip?.metadata else { return false }
        return metadata.bitsPerComponent != 8 || metadata.isHDR == true || VideoFormat.isXVYCCTransfer(metadata.transferFunction)
    }
    var compositesPlaybackViewport: Bool {
        activeCinematicPlan == nil && stabilizationEdges == .fill && (previewZoom != 1 || (trackingPreview != nil && effectiveLockStrength > 0)
                                       || (activeCameraMotion != nil && cameraStrength > 0))
    }

    @discardableResult
    func importVideo(_ load: () async throws -> VideoClip) async -> Bool {
        guard !isBusy else { return false }
        pause()
        isImporting = true
        defer { isImporting = false }

        do {
            await flushProject()
            let next = try await load()
            try Task.checkCancellation()
            let snapshot = ProjectSnapshot()
            do {
                let project = try await projectsStore.create(source: next.asset.url, snapshot: snapshot)
                install(next, project: project, snapshot: snapshot, motion: nil)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                install(next, project: nil, snapshot: snapshot, motion: nil)
                status = "프로젝트를 자동 저장하지 못했습니다."
                showError(error)
                return true
            }
            status = "미리보기에서 피사체를 탭하거나 영역을 드래그하세요."
            return true
        } catch is CancellationError {
            return false
        } catch {
            showError(error)
            return false
        }
    }

    func reloadProjects() async {
        await flushProject()
        do { projects = try await projectsStore.recent() }
        catch { showError(error) }
    }

    func renameProject(_ project: RecentProject, to name: String) async {
        do {
            let updated = try await projectsStore.rename(id: project.id, name: name)
            if currentProject?.id == project.id { currentProject = updated }
            updateRecent(updated)
        } catch { showError(error) }
    }

    @discardableResult
    func openProject(_ project: RecentProject, revision: UUID? = nil) async -> Bool {
        guard !isBusy else { return false }
        pause()
        isImporting = true
        defer { isImporting = false }
        do {
            await flushProject()
            let (stored, snapshot, url) = try await projectsStore.load(id: project.id, revisionID: revision)
            let next = try await MediaImport.openProjectMedia(url)
            let motion: TrackingPreview?
            if let tracking = snapshot.edits.tracking {
                motion = try await TrackingPreview.prepare(result: tracking, geometry: next.geometry)
            } else { motion = nil }
            let cinematicPreview: TrackingPreview?
            if let subject = snapshot.edits.cinematic?.subject {
                cinematicPreview = try await TrackingPreview.prepare(result: subject, geometry: next.geometry)
            } else { cinematicPreview = nil }
            try Task.checkCancellation()
            install(next, project: stored, snapshot: snapshot, motion: motion, cinematicPreview: cinematicPreview)
            if revision != nil { await flushProject() }
            status = revision == nil ? "프로젝트를 다시 열었습니다." : "선택한 편집 기록을 복원했습니다."
            return true
        } catch is CancellationError {
            return false
        } catch {
            showError(error)
            return false
        }
    }

    private func install(_ next: VideoClip, project: RecentProject?, snapshot: ProjectSnapshot, motion: TrackingPreview?,
                         cinematicPreview: TrackingPreview? = nil) {
        applyingProject = true
        defer { applyingProject = false }
        previewTask?.cancel()
        let item = AVPlayerItem(asset: next.asset)
        item.audioTimePitchAlgorithm = .timeDomain
        player.replaceCurrentItem(with: item)
        clip = next
        currentProject = project
        if let project { updateRecent(project) }
        let edits = snapshot.edits
        frameIndex = max(0, min(snapshot.frameIndex, next.frames.timestamps.count - 1))
        subjectSelection = edits.shapedSelection ?? edits.selection.map { SubjectSelection(shape: .rectangle, bounds: $0.rect) }
        selectionShape = subjectSelection?.shape ?? edits.selectionShape ?? .rectangle
        correctingFrame = edits.correctingFrame
        result = edits.tracking
        trackingPreview = motion
        plateMasks = edits.masks
        plateCover = edits.cover
        trackingMode = edits.trackingMode
        normalizeTrackingMode()
        isSubjectLockEnabled = edits.lockEnabled
        subjectLockStrength = edits.lockStrength
        isApproachBalanceEnabled = edits.speedEnabled
        approachBalanceStrength = edits.speedStrength
        previewZoom = edits.zoom
        stabilizationEdges = edits.edges
        framing = edits.framing ?? .init()
        cameraMotion = edits.cameraMotion
        isCameraStabilizationEnabled = edits.cameraEnabled ?? false
        cameraStrength = edits.cameraStrength ?? 1
        trim = edits.trim
        cinematic = edits.cinematic
        cinematicTarget = edits.cinematicTarget
        cinematicSelectionDraft = nil
        cinematicTracking = cinematicPreview
        isCinematicEnabled = edits.cinematicEnabled ?? false
        cinematicZoomLimit = edits.cinematicZoomLimit ?? CinematicPlan.defaultLimit
        cinematicSpeedEnabled = edits.cinematicSpeedEnabled ?? true
        pointPicker = nil
        refreshPlateCover()
    }

    private var projectSnapshot: ProjectSnapshot {
        ProjectSnapshot(frameIndex: frameIndex, edits: .init(
            selection: selection.map(PixelRect.init), shapedSelection: subjectSelection, selectionShape: selectionShape,
            correctingFrame: correctingFrame, tracking: result,
            masks: plateMasks, cover: plateCover, trackingMode: trackingMode, lockEnabled: isSubjectLockEnabled,
            lockStrength: subjectLockStrength, speedEnabled: isApproachBalanceEnabled, speedStrength: approachBalanceStrength,
            zoom: previewZoom, edges: stabilizationEdges, framing: framing, cameraMotion: cameraMotion,
            cameraEnabled: isCameraStabilizationEnabled, cameraStrength: cameraStrength, trim: trim,
            cinematic: cinematic, cinematicEnabled: isCinematicEnabled, cinematicZoomLimit: cinematicZoomLimit,
            cinematicSpeedEnabled: cinematicSpeedEnabled, cinematicTarget: cinematicTarget
        ))
    }

    private func scheduleProjectSave() {
        guard !applyingProject, currentProject != nil else { return }
        projectSaveTask?.cancel()
        projectSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled else { return }
            await self?.saveProject()
        }
    }

    func flushProject() async {
        projectSaveTask?.cancel()
        projectSaveTask = nil
        await saveProject()
    }

    private func saveProject() async {
        guard let id = currentProject?.id else { return }
        do {
            let saved = try await projectsStore.save(id: id, snapshot: projectSnapshot)
            if currentProject?.id == id { currentProject = saved }
            updateRecent(saved)
        } catch is CancellationError {
            return
        } catch { showError(error) }
    }

    private func updateRecent(_ project: RecentProject) {
        projects.removeAll { $0.id == project.id }
        projects.append(project)
        projects.sort { $0.updatedAt > $1.updatedAt }
    }

    func setSelectionShape(_ shape: SubjectShape) {
        guard !isBusy, !isPlaying else { return }
        selectionShape = shape
        if let selection { subjectSelection = SubjectSelection(shape: shape, bounds: selection) }
        normalizeTrackingMode()
        scheduleProjectSave()
    }

    private func normalizeTrackingMode() {
        if !selectionTrackingModes.contains(trackingMode), let mode = selectionTrackingModes.first {
            trackingMode = selectionTrackingModes.contains(.opticalFlowAccurate) ? .opticalFlowAccurate : mode
        }
    }

    func select(_ region: SubjectSelection) {
        guard canSelect, !region.bounds.isEmpty else { return }
        if var draft = cinematicSelectionDraft {
            guard isCinematicSeedFrame(frameIndex) else { return }
            draft.region = region
            cinematicSelectionDraft = draft
            return
        }
        subjectSelection = region
        status = "선택한 프레임에서 정방향 추적을 시작할 수 있습니다."
        scheduleProjectSave()
    }

    func suggestSubject() async {
        guard canSelect, let preview else { return }
        isSuggestingSubject = true
        defer { isSuggestingSubject = false }
        do {
            if let box = try await SubjectSuggestion.suggest(in: preview) {
                subjectSelection = SubjectSelection(shape: selectionShape, bounds: box)
                pointPicker = nil
                status = "추천 영역을 배치했습니다. 확인한 뒤 추적을 시작하세요."
                scheduleProjectSave()
            } else {
                status = "추천할 피사체를 찾지 못했습니다. 미리보기에서 영역을 지정하세요."
            }
        } catch is CancellationError {
            return
        } catch { showError(error) }
    }

    func beginPointPick(_ picker: PointPicker) {
        guard !isBusy, trackingPreview != nil else { return }
        pause()
        pointPicker = pointPicker == picker ? nil : picker
        if pointPicker != nil {
            status = picker == .subject ? "미리보기의 피사체에서 기준점을 찍으세요." : "미리보기에서 기준점이 향할 위치를 찍으세요."
        }
    }

    func pickPoint(inViewport point: CGPoint, transform: ViewportTransform) {
        guard canSelect, let pointPicker else { return }
        let point = StabilizationFraming.unitPoint(point)
        switch pointPicker {
        case .subject:
            guard let time = currentTime,
                  let local = trackingPreview?.subjectAnchor(at: time, sourcePoint: transform.sourcePoint(for: point)) else {
                status = "추적이 유효한 프레임에서 기준점을 찍으세요."
                return
            }
            framing.subject = local
        case .start:
            framing.start = point
        case .end:
            framing.end = point
        }
        self.pointPicker = nil
        status = "구도 기준을 적용했습니다."
    }

    func setFramingTime(start: Bool) {
        guard let playhead = currentTime, let trackingPreview else { return }
        let time = min(trackingPreview.lastTime, max(trackingPreview.firstTime, playhead))
        if start {
            guard time < (framing.endTime?.time ?? trackingPreview.lastTime) else {
                status = "시작 시각은 끝 시각보다 먼저여야 합니다."
                return
            }
            framing.startTime = MediaTimestamp(time)
        } else {
            guard time > (framing.startTime?.time ?? trackingPreview.firstTime) else {
                status = "끝 시각은 시작 시각보다 나중이어야 합니다."
                return
            }
            framing.endTime = MediaTimestamp(time)
        }
    }

    func adjustSelection(_ component: SelectionComponent, value: Double) {
        guard canSelect, let subjectSelection else { return }
        let target = component.setting(CGFloat(value), in: subjectSelection.bounds)
        self.subjectSelection = subjectSelection.fitted(to: target)
        scheduleProjectSave()
    }

    func editTrackedRegion() {
        guard canSelect, let clip, let result else { return }
        let sample = currentSample?.bounds != nil ? currentSample : result.samples.first
        guard let sample, sample.bounds != nil else { return }
        seek(to: sample.frameIndex)
        correctingFrame = nil
        editSelection(from: sample, geometry: clip.geometry)
        status = "영역을 조정한 뒤 정방향 추적을 다시 시작하세요."
        scheduleProjectSave()
    }

    func startCorrection() {
        guard canSelect, let clip, let result, currentSample != nil else { return }
        correctingFrame = frameIndex
        if subjectSelection == nil, let sample = currentSample?.bounds == nil ? result.sample(at: frameIndex - 1) : currentSample {
            editSelection(from: sample, geometry: clip.geometry)
        }
        status = "현재 프레임의 영역을 고친 뒤 수정 적용을 누르세요."
        scheduleProjectSave()
    }

    private func editSelection(from sample: TrackSample, geometry: VideoGeometry) {
        guard let bounds = sample.bounds else { return }
        let box = geometry.displayRect(fromSourcePixels: bounds.rect).intersection(ViewportTransform.bounds)
        subjectSelection = sample.outline.flatMap { SubjectSelection(trackedOutline: $0.map(geometry.displayPoint(fromSourcePixels:))) }
            ?? SubjectSelection(shape: selectionShape, bounds: box)
        selectionShape = subjectSelection?.shape ?? selectionShape
        normalizeTrackingMode()
    }

    func resetSubject() {
        guard !isBusy, clip != nil else { return }
        pause()
        subjectSelection = nil
        result = nil
        correctingFrame = nil
        trackingPreview = nil
        pointPicker = nil
        status = "피사체를 초기화했습니다. 새 영역을 선택하세요."
        scheduleProjectSave()
    }

    func seek(to index: Int) {
        guard !isBusy, let clip else { return }
        let target = min(max(0, index), clip.frames.timestamps.count - 1)
        if isPlaying {
            stopPlayback()
        } else if target == frameIndex {
            return
        }
        if target != frameIndex {
            subjectSelection = nil
            correctingFrame = nil
            cinematicSelectionDraft?.region = nil
        }
        frameIndex = target
        loadPreview()
        scheduleProjectSave()
    }

    func frame(at boundary: ClipTrim.Boundary) -> Int {
        let range = keptFrames
        return boundary == .start ? range.lowerBound : range.upperBound
    }

    func allowedTrimFrames(for boundary: ClipTrim.Boundary) -> ClosedRange<Int> {
        guard let clip, let activeTrim else { return 0...0 }
        return activeTrim.allowedFrames(for: boundary, in: clip.frames)
    }

    func trimAtPlayhead(_ boundary: ClipTrim.Boundary) {
        guard allowedTrimFrames(for: boundary).contains(frameIndex) else { return }
        setTrimBoundary(boundary, to: frameIndex, reveal: false)
    }

    func setTrimBoundary(_ boundary: ClipTrim.Boundary, to index: Int, reveal: Bool = true) {
        guard !isBusy, let clip, let activeTrim else { return }
        pause()
        let updated = activeTrim.setting(boundary, to: index, in: clip.frames)
        trim = updated == .entire(clip.frames) ? nil : updated
        if reveal { seek(to: frame(at: boundary)) }
        status = "남길 프레임 \(updated.first + 1)–\(updated.last + 1)"
        scheduleProjectSave()
    }

    func clearTrim() {
        guard !isBusy else { return }
        pause()
        trim = nil
        status = "영상 전체 구간을 사용합니다."
        scheduleProjectSave()
    }

    func playKeptRange() {
        guard !isBusy, cinematicSelectionDraft == nil, clip != nil else { return }
        seek(to: keptFrames.lowerBound)
        togglePlayback()
    }

    func togglePlayback() {
        if isPlaying {
            pause()
            return
        }
        guard !isBusy, cinematicSelectionDraft == nil, let clip, let currentTime else { return }
        subjectSelection = nil
        correctingFrame = nil
        pointPicker = nil
        let kept = keptFrames
        let start = clip.frames.timestamps[kept.lowerBound]
        let target = kept.contains(frameIndex) && (frameIndex != kept.upperBound || kept.count == 1) ? currentTime : start
        player.currentItem?.forwardPlaybackEndTime = trim?.timeRange(in: clip).end ?? .invalid
        refreshPlaybackComposition()
        isPlaying = true
        previewTask?.cancel()
        playbackTask = Task {
            let reached = await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            guard !Task.isCancelled, isPlaying else { return }
            if reached {
                let rate = approachRate(at: target)
                player.defaultRate = rate
                player.play()
                playbackRate = rate
                syncPlaybackTime()
            } else {
                pause()
                showError(MediaError.frameUnavailable)
            }
        }
    }

    func syncPlaybackTime() {
        guard isPlaying, player.rate > 0, let clip else { return }
        let time = player.currentTime()
        guard time.isNumeric else { return }
        if let trim, time >= trim.timeRange(in: clip).end {
            seek(to: keptFrames.upperBound)
            return
        }
        let index = clip.frames.index(atOrBefore: time)
        if frameIndex != index { frameIndex = index }
        if player.timeControlStatus == .playing {
            let target = approachRate(at: time)
            let delta = target - player.rate
            if abs(delta) > 0.01 {
                // Ramp the rate in small steps to protect smooth video and audio playback.
                player.rate += min(0.075, max(-0.075, delta))
            }
            if playbackRate != player.rate { playbackRate = player.rate }
        }
    }

    private func approachRate(at time: CMTime) -> Float {
        guard effectiveSpeedStrength > 0 else { return 1 }
        return playbackSubject?.playbackRate(at: time, strength: effectiveSpeedStrength) ?? 1
    }

    func toggleSpeedPreview() {
        if activeCinematicPlan == nil { isApproachBalanceEnabled.toggle() }
        else { cinematicSpeedEnabled.toggle() }
    }

    func updatePreviewSpeed() {
        guard isPlaying else { return }
        let next = approachRate(at: player.currentTime())
        player.defaultRate = next
        if player.timeControlStatus == .playing { player.rate = next }
        playbackRate = next
    }

    func analyzeCameraMotion() {
        guard let clip, !isBusy else { return }
        pause()
        cameraProgress = TrackingProgress(processed: 0, total: clip.frames.timestamps.count)
        cameraTask = Task {
            defer { cameraProgress = nil; cameraTask = nil }
            do {
                let result = try await CameraStabilization.analyze(clip: clip) { self.cameraProgress = $0 }
                try Task.checkCancellation()
                cameraMotion = result
                isCameraStabilizationEnabled = true
                pointPicker = nil
                status = "일반 영상 안정화를 적용했습니다."
            } catch is CancellationError {
                status = "움직임 분석을 취소했습니다."
            } catch { showError(error) }
        }
    }

    func cancelCameraAnalysis() { cameraTask?.cancel() }

    private func isCinematicSeedFrame(_ index: Int) -> Bool {
        let range = keptFrames
        return index >= range.lowerBound && index < range.upperBound
    }

    func beginCinematicSelection() {
        guard canPickCinematicTarget else { return }
        pause()
        guard canPickCinematicTarget else { return }
        pointPicker = nil
        let remembered = cinematicTarget.flatMap { $0.frameIndex == frameIndex ? $0.selection : nil }
        let initial = remembered ?? subjectSelection
        cinematicSelectionDraft = .init(shape: initial?.shape ?? cinematicTarget?.selection.shape ?? .rectangle, region: initial)
        status = "미리보기에서 시네마틱 피사체에 맞춰 영역을 그리세요."
    }

    func changeCinematicSelectionShape(_ shape: SubjectShape) {
        guard var draft = cinematicSelectionDraft else { return }
        draft.shape = shape
        if let region = draft.region { draft.region = SubjectSelection(shape: shape, bounds: region.bounds) }
        cinematicSelectionDraft = draft
    }

    func finishCinematicSelection() {
        guard canSelect, canPickCinematicTarget, let region = cinematicSelectionDraft?.region else { return }
        cinematicTarget = .init(frameIndex: frameIndex, selection: region)
        cinematicSelectionDraft = nil
        scheduleProjectSave()
        analyzeCinematic()
    }

    func cancelCinematicSelection() { cinematicSelectionDraft = nil }

    func clearCinematicTarget() {
        guard !isBusy else { return }
        cinematicTarget = nil
        status = "직접 지정을 해제했습니다. 시네마틱 분석을 실행하세요."
        scheduleProjectSave()
    }

    func analyzeCinematic() {
        guard let clip, !isBusy, cinematicSelectionDraft == nil, canAnalyzeCinematicTarget else { return }
        pause()
        let kept = keptFrames
        let manualTarget = cinematicTarget
        var seedIndex = kept.lowerBound
        var seed: SubjectSelection?
        if let manualTarget {
            seed = manualTarget.selection
            seedIndex = manualTarget.frameIndex
        } else if let selection = subjectSelection, isCinematicSeedFrame(frameIndex) {
            seed = selection
            seedIndex = frameIndex
        } else if let previous = result?.samples.first(where: { $0.bounds != nil && isCinematicSeedFrame($0.frameIndex) }),
                  let bounds = previous.bounds {
            let box = clip.geometry.displayRect(fromSourcePixels: bounds.rect).intersection(ViewportTransform.bounds)
            if !box.isEmpty {
                seed = previous.outline.flatMap { SubjectSelection(trackedOutline: $0.map(clip.geometry.displayPoint(fromSourcePixels:))) }
                    ?? SubjectSelection(shape: .rectangle, bounds: box)
                seedIndex = previous.frameIndex
            }
        }
        let sourceTime = clip.frames.timestamps[seedIndex]
        let composition = framing
        cinematicStage = .subject
        cinematicProgress = TrackingProgress(processed: 0, total: clip.frames.timestamps.count)
        pointPicker = nil
        cinematicTask = Task {
            defer { cinematicTask = nil; cinematicProgress = nil; cinematicStage = nil }
            do {
                let image = seed == nil ? (try? await PreviewFrame.image(in: clip.asset, at: sourceTime)) : nil
                try Task.checkCancellation()
                let (edit, motion) = try await CinematicEdit.analyze(clip: clip, startFrame: seedIndex, selection: seed,
                                                                   preview: image, requireSubject: manualTarget != nil,
                                                                   framing: composition) { stage, progress in
                    self.cinematicStage = stage
                    self.cinematicProgress = progress
                }
                try Task.checkCancellation()
                cinematic = edit
                cinematicTracking = motion
                isCinematicEnabled = true
                status = motion == nil ? "시네마틱 배경 안정화를 적용했습니다." : "시네마틱 추적과 안정화를 적용했습니다."
            } catch is CancellationError {
                status = "시네마틱 분석을 취소했습니다."
            } catch { showError(error) }
        }
    }

    func cancelCinematic() { cinematicTask?.cancel() }

    func playbackEnded(_ notification: Notification) {
        guard isPlaying, let item = notification.object as? AVPlayerItem, item === player.currentItem else { return }
        seek(to: keptFrames.upperBound)
    }

    func pause() {
        guard isPlaying else { return }
        syncPlaybackTime()
        stopPlayback()
        loadPreview()
        scheduleProjectSave()
    }

    private func stopPlayback() {
        playbackTask?.cancel()
        playbackTask = nil
        isPlaying = false
        player.pause()
        playbackRate = 1
        player.currentItem?.cancelPendingSeeks()
    }

    private func loadPreview() {
        previewTask?.cancel()
        preview = nil
        previewError = nil
        guard let clip, let currentTime else { return }
        let masks = plateMasks?.masks(at: frameIndex) ?? []
        let cover = plateCover
        previewLoading = true
        previewTask = Task {
            do {
                let image = try await PreviewFrame.image(in: clip.asset, at: currentTime, masks: masks, cover: cover)
                guard !Task.isCancelled else { return }
                preview = image
            } catch {
                guard !Task.isCancelled else { return }
                previewError = error.localizedDescription
            }
            previewLoading = false
        }
    }

    func beginTracking() {
        guard canSelect, let clip, let subjectSelection else { return }
        let start = frameIndex
        let mode = trackingMode
        let prefix = correctingFrame == start ? result : nil
        progress = TrackingProgress(processed: 0, total: clip.frames.timestamps.count - start)
        status = "선택 영역을 분석하는 중입니다."
        trackingTask = Task {
            defer {
                progress = nil
                trackingTask = nil
            }
            do {
                let tracked = try await TrackingEngine.track(clip: clip, startFrame: start, displayRegion: subjectSelection.bounds,
                                                              displayOutline: subjectSelection.trackingOutline, mode: mode) {
                    self.progress = $0
                }
                let next = prefix?.replacingSuffix(with: tracked) ?? tracked
                let motion = try await TrackingPreview.prepare(result: next, geometry: clip.geometry)
                try Task.checkCancellation()
                result = next
                trackingPreview = motion
                self.subjectSelection = nil
                correctingFrame = nil
                scheduleProjectSave()
                if prefix != nil, tracked.termination == .endOfClip {
                    status = "수정 프레임부터 다시 추적했습니다."
                } else if tracked.samples.count == 1 {
                    status = "선택한 시점 이후에 추적할 프레임이 없습니다."
                } else if !next.hasTrackedFrames {
                    status = "다음 프레임에서 피사체를 추적하지 못했습니다. 시작 프레임 또는 영역을 바꿔 보세요."
                } else if next.termination == .targetLost {
                    status = "피사체를 놓친 지점까지 추적했습니다. 재생해서 결과를 확인하세요."
                } else {
                    status = "추적을 완료했습니다. 재생해서 결과를 확인하세요."
                }
            } catch is CancellationError {
                status = "추적을 취소했습니다."
            } catch {
                status = "추적 오류가 발생했습니다."
                showError(error)
            }
        }
    }

    func cancelTracking() {
        trackingTask?.cancel()
    }

    func scanPlates(manual: Bool = false) {
        guard let clip, !isBusy else { return }
        let region = manual ? subjectSelection : nil
        if manual, region == nil { return }
        pause()
        let start = manual ? frameIndex : 0
        plateProgress = TrackingProgress(processed: 0, total: clip.frames.timestamps.count - start)
        status = manual ? "지정한 가림 영역을 추적하는 중입니다." : "영상에서 번호판을 찾는 중입니다."
        plateTask = Task {
            defer {
                plateProgress = nil
                plateTask = nil
            }
            do {
                let masks: PlateTrackResult
                if let region {
                    let manual = try await TrackingEngine.track(clip: clip, startFrame: start, displayRegion: region.bounds,
                                                                displayOutline: region.trackingOutline) {
                        self.plateProgress = $0
                    }
                    let existing = plateMasks ?? PlateTrackResult(regions: Array(repeating: [], count: clip.frames.timestamps.count))
                    masks = existing.adding(manual, geometry: clip.geometry)
                } else {
                    masks = try await PlateTracker.scan(clip: clip) { self.plateProgress = $0 }
                }
                try Task.checkCancellation()
                plateMasks = masks
                refreshPlateCover()
                scheduleProjectSave()
                status = masks.hasDetections
                    ? "가려진 영상을 재생해 확인하세요. 빠진 영역은 직접 추가할 수 있습니다."
                    : "번호판을 찾지 못했습니다. 가릴 영역을 선택한 뒤 직접 추가하세요."
            } catch is CancellationError {
                status = "번호판 추적을 취소했습니다."
            } catch {
                status = "번호판 추적 중 오류가 발생했습니다."
                showError(error)
            }
        }
    }

    func cancelPlateScan() {
        plateTask?.cancel()
    }

    func clearPlateMasks() {
        guard !isBusy else { return }
        plateMasks = nil
        refreshPlateCover()
        status = "번호판 가림을 초기화했습니다."
        scheduleProjectSave()
    }

    func refreshPlateCover() {
        refreshPlaybackComposition()
        if !isPlaying { loadPreview() }
    }

    func refreshPlaybackComposition() {
        guard let clip, let item = player.currentItem else { return }
        if compositesPlaybackViewport {
            item.videoComposition = VideoPhotoExport.composition(clip: clip, appearance: .init(
                plates: plateMasks, cover: plateCover, tracking: trackingPreview,
                lockStrength: effectiveLockStrength, zoom: previewZoom, edges: stabilizationEdges, framing: framing,
                cameraMotion: activeCameraMotion, cameraStrength: cameraStrength
            ), preview: true)
        } else if let masks = plateMasks, masks.hasDetections {
            item.videoComposition = VideoPhotoExport.composition(clip: clip,
                appearance: .init(plates: masks, cover: plateCover), preview: true)
        } else {
            item.videoComposition = nil
        }
    }

    func deliverMovie(
        to destination: MovieDestination, original: Bool, container: VideoPhotoExport.Container = .mov,
        colorPolicy: VideoPhotoExport.ColorPolicy = .original
    ) {
        guard let clip, !isBusy else { return }
        pause()
        if original, destination == .files {
            movieDelivery = MovieDelivery(source: clip.source)
            return
        }
        isSavingMovie = true
        status = "내보낼 영상을 준비하는 중입니다."
        let appearance = VideoPhotoExport.Appearance(
            plates: plateMasks, cover: plateCover, tracking: playbackSubject,
            lockStrength: effectiveLockStrength, zoom: previewZoom, speedStrength: effectiveSpeedStrength,
            edges: stabilizationEdges, framing: framing, cameraMotion: activeCameraMotion, cameraStrength: cameraStrength,
            cinematicPlan: activeCinematicPlan, cinematicZoomLimit: cinematicZoomLimit
        )
        let trimmedRange = trim
        saveTask = Task {
            defer {
                isSavingMovie = false
                saveTask = nil
            }
            do {
                if destination == .photos { try await PhotoLibrarySave.authorize() }
                let delivery: MovieDelivery
                if original {
                    delivery = MovieDelivery(source: clip.source)
                } else {
                    delivery = try MovieDelivery(sourceName: clip.metadata.fileName, container: container)
                    try await VideoPhotoExport.render(clip: clip, appearance: appearance, colorPolicy: colorPolicy,
                                                      container: container, trim: trimmedRange, to: delivery.url)
                }
                try Task.checkCancellation()
                switch destination {
                case .photos:
                    try await PhotoLibrarySave.save(delivery.url, type: .video)
                    status = "사진 앱에 영상을 저장했습니다."
                case .files:
                    movieDelivery = delivery
                    status = "파일을 저장할 위치를 선택하세요."
                }
            } catch is CancellationError {
                status = "영상 저장을 취소했습니다."
            } catch {
                status = "영상 저장 중 오류가 발생했습니다."
                showError(error)
            }
        }
    }

    func finishMovieDelivery(saved: Bool) {
        guard movieDelivery != nil else { return }
        movieDelivery = nil
        status = saved ? "파일 앱에 영상을 저장했습니다." : "파일 저장을 취소했습니다."
    }

    func cancelMovieSave() {
        saveTask?.cancel()
    }

    func showError(_ error: Error) {
        errorMessage = error.localizedDescription
    }
}
