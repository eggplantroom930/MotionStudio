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
    @Published private(set) var originalPreview: CGImage?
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
    @Published var privacySelection: UUID?
    @Published var privacyDrawing: PrivacyShape.Form?
    @Published var privacySettings = PrivacyAnalysis() { didSet { scheduleProjectSave() } }
    @Published var privacyModelRevision = 0
    @Published private(set) var isPrivacyPaused = false
    private var privacyControl: PrivacyAnalysisControl?
    @Published var plateCover: PlateCover = .mosaic { didSet { scheduleProjectSave() } }
    @Published private(set) var isSavingMovie = false
    @Published private(set) var movieProgress: ExportProgress?
    @Published private(set) var movieDelivery: MovieDelivery?
    @Published private(set) var isImporting = false
    @Published private(set) var isPlaying = false
    @Published var isSubjectLockEnabled = true { didSet { scheduleProjectSave() } }
    @Published var trackingMode: TrackingMode = .vision { didSet { scheduleProjectSave() } }
    @Published var autoRecoverSubject = false { didSet { scheduleProjectSave() } }
    @Published var subjectLockStrength = 1.0 { didSet { scheduleProjectSave() } }
    @Published var isApproachBalanceEnabled = false { didSet { scheduleProjectSave() } }
    @Published var approachBalanceStrength = 1.0 { didSet { scheduleProjectSave() } }
    @Published var speedAnalysisMode = SpeedAnalysisMode.light { didSet { scheduleProjectSave() } }
    @Published var speedEngine: CinematicTracker = CinematicTracker.pointModels.first(where: { $0.modelURL != nil }) ?? .openCV
    @Published private(set) var speedEngineUsed: CinematicTracker?
    @Published var motionBlur = MotionBlurSettings() {
        didSet { if !applyingProject { refreshPlateCover() }; scheduleProjectSave() }
    }
    @Published var previewZoom = 1.0 { didSet { scheduleProjectSave() } }
    @Published var stabilizationEdges: StabilizationEdges = .fill { didSet { scheduleProjectSave() } }
    @Published var framing = StabilizationFraming() { didSet { scheduleProjectSave() } }
    @Published private(set) var pointPicker: PointPicker?
    @Published private(set) var cameraMotion: CameraStabilization?
    @Published private(set) var cameraProgress: TrackingProgress?
    @Published var prefersBackgroundStabilization = false
    @Published private(set) var trim: ClipTrim?
    @Published private(set) var cuts: [CutSegment] = []
    @Published private(set) var activeCutID: UUID?
    @Published private(set) var timelineEnabled = false
    @Published private(set) var tailGap: MediaTimestamp?
    @Published private(set) var timelineMedia: [TimelineSource] = []
    @Published private(set) var primaryMedia: TimelineSource?
    @Published private(set) var currentSourceID: UUID?
    @Published var timelineSnapping = true
    @Published var isEnteringTimelineText = false
    @Published private(set) var playheadGap: CMTime?
    @Published private(set) var isSequencePlaying = false
    @Published var previewQuality = PreviewFrame.Quality.auto { didSet { refreshPlateCover() } }
    @Published var exportResolution = VideoPhotoExport.Resolution.source
    @Published var exportCadence = VideoPhotoExport.Cadence.source
    @Published private var timelineUndo: [ProjectSnapshot] = []
    @Published private var timelineRedo: [ProjectSnapshot] = []
    @Published private var pendingEdit: ProjectSnapshot?
    private var editBaseline: ProjectSnapshot?
    private var editTask: Task<Void, Never>?
    private var legacyCutLook = CutSegment.Look()
    private var speedEvidence: TrackingResult?
    private var speedPreview: TrackingPreview?
    @Published private(set) var isOpeningCut = false
    @Published private(set) var cinematic: CinematicEdit?
    @Published private(set) var cinematicTarget: CinematicEdit.Target?
    @Published private(set) var cinematicSelectionDraft: CinematicSelectionDraft?
    @Published private(set) var cinematicProgress: TrackingProgress?
    @Published private(set) var speedProgress: TrackingProgress?
    @Published private(set) var cinematicStage: CinematicEdit.Stage?
    @Published private(set) var cinematicAnalyzingEngine: CinematicTracker?
    @Published var cinematicEngine: CinematicTracker = CinematicTracker.available.first ?? .openCV
    @Published var analysisQuality: AnalysisQuality = .custom
    @Published var analysisStages: [CinematicTracker] = []
    @Published var trackingFusion: TrackingFusion = .confidence
    @Published var unlimitedAnalysis = false
    @Published var reuseAnalysisPasses = false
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
    private var isSeekingForPlayback = false
    private var plateTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var projectSaveTask: Task<Void, Never>?
    private var cameraTask: Task<Void, Never>?
    private var cinematicTask: Task<Void, Never>?
    private var speedTask: Task<Void, Never>?
    private var cinematicTracking: TrackingPreview?
    private final class CachedPreview {
        let original: CGImage
        let edited: CGImage

        init(original: CGImage, edited: CGImage) {
            self.original = original
            self.edited = edited
        }

        var bytes: Int {
            original.bytesPerRow * original.height + (original === edited ? 0 : edited.bytesPerRow * edited.height)
        }
    }

    private let previewCache: NSCache<NSNumber, CachedPreview> = {
        let cache = NSCache<NSNumber, CachedPreview>()
        cache.countLimit = 8
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()
    private let projectsStore = ProjectStore.shared
    private var applyingProject = false
    private var sourceLooks: [String: TimelineSource.Look] = [:]
    private var sourceCache: [String: VideoClip] = [:]
    private var projectURL: URL?
    private let provisionalCutID = UUID()
    private var gapPlayback: Task<Void, Never>?
    private var gapClock: (time: CMTime, started: Date)?
    private var currentCut: CutSegment? { cuts.first { $0.id == activeCutID } }
    private var currentLook: TimelineSource.Look {
        .init(masks: plateMasks, camera: cameraMotion, cameraEnabled: isCameraStabilizationEnabled, framing: framing)
    }
    var canUndoTimeline: Bool { !isBusy && (!timelineUndo.isEmpty || pendingEdit.map { $0.edits != editBaseline?.edits } == true) }
    var canRedoTimeline: Bool { !isBusy && pendingEdit == nil && !timelineRedo.isEmpty }
    var editSequence: EditSequence { .init(cuts: recordedCuts, tailGap: tailGap) }
    var displaySequence: EditSequence {
        if !timelineEnabled, let clip, let trim = activeTrim {
            let range = trim.timeRange(in: clip)
            return EditSequence(cuts: [CutSegment(id: provisionalCutID, bounds: .entire(clip.frames), trim: trim,
                                                    duration: MediaTimestamp(range.duration), sourceStart: MediaTimestamp(range.start))], tailGap: nil)
        }
        return editSequence
    }
    var hasTimelineSelection: Bool { !timelineEnabled || activeCutID != nil }
    var hasSelectedCut: Bool { activeCutID != nil && currentCut != nil }
    var transportPlaying: Bool { isPlaying || isSequencePlaying }
    var canToggleTransport: Bool { transportPlaying || (!isBusy && clip != nil && hasTimelineSelection && cinematicSelectionDraft == nil) }
    var selectedCutName: String? { currentCut?.name }

    var isTracking: Bool { progress != nil }
    var isBusy: Bool {
        isTracking || isImporting || isOpeningCut || plateProgress != nil || cameraProgress != nil || cinematicProgress != nil || speedProgress != nil || isSavingMovie || isSuggestingSubject
    }
    var canSelect: Bool { preview != nil && !isPlaying && !isBusy && hasTimelineSelection }
    var currentTime: CMTime? {
        guard let frames = clip?.frames.timestamps, frames.indices.contains(frameIndex) else { return nil }
        return frames[frameIndex]
    }
    private var activeTrim: ClipTrim? { clip.map { trim ?? .entire($0.frames) } }
    var editableFrames: ClosedRange<Int> {
        guard let clip else { return 0...0 }
        return (currentCut?.bounds ?? .entire(clip.frames)).indices(in: clip.frames)
    }
    var canSplitAtPlayhead: Bool {
        let range = keptFrames
        return hasTimelineSelection && playheadGap == nil && !isBusy && frameIndex > range.lowerBound && frameIndex <= range.upperBound
    }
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

    private var activeTrackingResult: TrackingResult? { activeCinematicPlan == nil ? result : cinematic?.subject }
    var currentSample: TrackSample? { activeTrackingResult?.sample(at: frameIndex) }
    var canCorrectTracking: Bool {
        canSelect && keptFrames.contains(frameIndex) &&
            activeTrackingResult?.samples.first.map { $0.frameIndex <= frameIndex } == true
    }
    var canPickCinematicTarget: Bool { clip != nil && hasTimelineSelection && playheadGap == nil && !isBusy && isCinematicSeedFrame(frameIndex) }
    var canAnalyzeCinematicTarget: Bool { cinematicTarget.map { isCinematicSeedFrame($0.frameIndex) } ?? true }
    var activeCinematicPlan: CinematicPlan? { isCinematicEnabled ? cinematic?.plan : nil }
    var playbackSubject: TrackingPreview? { activeCinematicPlan == nil ? trackingPreview : cinematicTracking }
    private var speedSubject: TrackingPreview? { speedPreview ?? playbackSubject }
    var canBalanceSpeed: Bool { speedSubject?.canBalanceApproach(in: speedAnalysisMode) == true }
    var activeSpeedEngines: [CinematicTracker] { CinematicTracker.available.filter { $0 != .highest } }

    var cinematicPipeline: TrackingAnalysisPipeline {
        let timeLimit = unlimitedAnalysis ? nil : 90
        let engines = analysisQuality == .custom ? [cinematicEngine] + analysisStages : analysisQuality.engines
        return .init(engines: engines, fusion: trackingFusion, timeLimit: timeLimit)
    }
    var activeCameraMotion: CameraStabilization? { isCameraStabilizationEnabled && activeCinematicPlan == nil ? cameraMotion : nil }
    var effectiveLockStrength: Double { isSubjectLockEnabled && activeCameraMotion == nil && activeCinematicPlan == nil ? subjectLockStrength : 0 }
    var currentPreviewSpeed: Float { isPlaying ? playbackRate : (currentTime.map(approachRate(at:)) ?? 1) }
    var stabilizationViewport: StabilizationViewport {
        if activeCinematicPlan != nil { return .init(zoom: 1, edges: .black) }
        return .init(zoom: CGFloat(previewZoom), edges: stabilizationEdges)
    }
    var speedPreviewEnabled: Bool { activeCinematicPlan == nil ? isApproachBalanceEnabled : cinematicSpeedEnabled }
    var effectiveSpeedStrength: Double {
        guard speedPreviewEnabled, canBalanceSpeed else { return 0 }
        return approachBalanceStrength
    }
    var hasMovieEdits: Bool {
        trim != nil || activeCinematicPlan != nil || plateMasks?.hasDetections == true || previewZoom != 1 || effectiveSpeedStrength > 0 || motionBlur.enabled
            || exportResolution != .source || exportCadence != .source
            || (trackingPreview != nil && effectiveLockStrength > 0) || (activeCameraMotion != nil && cameraStrength > 0)
    }
    var canStreamCopyTimeline: Bool {
        guard timelineEnabled, !cuts.isEmpty, exportResolution == .source, exportCadence == .source else { return false }
        return recordedCuts.allSatisfy { cut in
            let look = cut.sourceID == currentSourceID ? currentLook : sourceLooks[TimelineSource.key(cut.sourceID)]
            let adjustments = cut.look ?? legacyCutLook
            return !(cut.cinematic.enabled && cut.cinematic.edit != nil)
                && !(cut.tracking != nil && (adjustments.lockEnabled || adjustments.speedEnabled))
                && !(adjustments.speedEvidence != nil && adjustments.speedEnabled)
                && adjustments.zoom == 1 && !adjustments.blur.enabled
                && look?.masks?.hasDetections != true && look?.cameraEnabled != true
        }
    }
    var needsRec709ForMovie: Bool {
        guard let metadata = clip?.metadata else { return false }
        return metadata.bitsPerComponent != 8 || metadata.isHDR == true || VideoFormat.isXVYCCTransfer(metadata.transferFunction)
    }
    var compositesPlaybackViewport: Bool {
        motionBlur.enabled || (activeCinematicPlan == nil && stabilizationEdges == .fill && (previewZoom != 1 || (trackingPreview != nil && effectiveLockStrength > 0)
                                       || (activeCameraMotion != nil && cameraStrength > 0))
        )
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
            let cut = snapshot.edits.cuts?.first { $0.id == snapshot.activeCutID } ?? snapshot.edits.cuts?.first
            let media = snapshot.media?.first { $0.id == cut?.sourceID }
            let activeURL = media == nil ? url : try await projectsStore.sourceURL(id: stored.id, media: media)
            let next = try await MediaImport.openProjectMedia(activeURL)
            let motion: TrackingPreview?
            if let tracking = cut?.tracking ?? snapshot.edits.tracking {
                motion = try await TrackingPreview.prepare(result: tracking, geometry: next.geometry)
            } else { motion = nil }
            let cinematicPreview: TrackingPreview?
            if let subject = (cut?.cinematic.edit ?? snapshot.edits.cinematic)?.subject {
                cinematicPreview = try await TrackingPreview.prepare(result: subject, geometry: next.geometry)
            } else { cinematicPreview = nil }
            let speedMotion = try await prepareSpeed(cut?.look?.speedEvidence ?? snapshot.edits.speedEvidence, in: next)
            try Task.checkCancellation()
            install(next, project: stored, snapshot: snapshot, motion: motion, cinematicPreview: cinematicPreview,
                    speedMotion: speedMotion, primaryURL: url)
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
                         cinematicPreview: TrackingPreview? = nil, speedMotion: TrackingPreview? = nil,
                         primaryURL: URL? = nil, restoreHistory: Bool = false) {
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
        cuts = edits.cuts ?? []
        activeCutID = cuts.first { $0.id == snapshot.activeCutID }?.id ?? (snapshot.playheadGap == nil ? cuts.first?.id : nil)
        timelineEnabled = edits.timelineEnabled ?? !cuts.isEmpty
        tailGap = edits.tailGap
        timelineMedia = snapshot.media ?? []
        currentSourceID = currentCut?.sourceID
        primaryMedia = snapshot.primaryMedia ?? (currentSourceID == nil ? TimelineSource(clip: next) : nil)
        projectURL = primaryURL ?? (project == nil ? next.asset.url : nil)
        sourceLooks = edits.sourceLooks ?? [:]
        sourceCache = [TimelineSource.key(currentSourceID): next]
        if !restoreHistory {
            timelineUndo = []
            timelineRedo = []
        }
        editTask?.cancel()
        pendingEdit = nil
        playheadGap = snapshot.playheadGap?.time
        for index in cuts.indices where cuts[index].sourceID == currentSourceID && cuts[index].duration == nil {
            let timeRange = cuts[index].trim.timeRange(in: next)
            cuts[index].duration = MediaTimestamp(timeRange.duration)
            cuts[index].sourceStart = MediaTimestamp(timeRange.start)
        }
        let range = editableFrames
        frameIndex = min(range.upperBound, max(range.lowerBound, snapshot.frameIndex))
        subjectSelection = edits.shapedSelection ?? edits.selection.map { SubjectSelection(shape: .rectangle, bounds: $0.rect) }
        selectionShape = subjectSelection?.shape ?? edits.selectionShape ?? .rectangle
        correctingFrame = edits.correctingFrame
        result = currentCut?.tracking ?? edits.tracking
        trackingPreview = motion
        let look = sourceLooks[TimelineSource.key(currentSourceID)]
        privacySelection = nil
        privacyDrawing = nil
        privacySettings = edits.privacyAnalysis ?? PrivacyAnalysis()
        plateMasks = look?.masks ?? edits.masks
        plateCover = edits.cover
        trackingMode = edits.trackingMode
        autoRecoverSubject = edits.autoRecoverSubject ?? false
        normalizeTrackingMode()
        legacyCutLook = .init(lockEnabled: edits.lockEnabled, lockStrength: edits.lockStrength,
                              speedEnabled: edits.speedEnabled, speedStrength: edits.speedStrength,
                              speedMode: edits.speedMode ?? .light, speedEvidence: edits.speedEvidence,
                              speedEngineUsed: edits.speedEngineUsed, zoom: edits.zoom, edges: edits.edges,
                              blur: edits.blur ?? .init())
        applyCutLook(currentCut?.look ?? legacyCutLook)
        speedPreview = speedMotion
        framing = look?.framing ?? edits.framing ?? .init()
        cameraMotion = look?.camera ?? edits.cameraMotion
        isCameraStabilizationEnabled = look?.cameraEnabled ?? edits.cameraEnabled ?? false
        cameraStrength = edits.cameraStrength ?? 1
        trim = currentCut?.trim ?? edits.trim
        cinematic = currentCut?.cinematic.edit ?? edits.cinematic
        cinematicTarget = currentCut?.cinematic.target ?? edits.cinematicTarget
        cinematicSelectionDraft = nil
        cinematicTracking = cinematicPreview
        isCinematicEnabled = currentCut?.cinematic.enabled ?? edits.cinematicEnabled ?? false
        cinematicZoomLimit = currentCut?.cinematic.zoomLimit ?? edits.cinematicZoomLimit ?? CinematicPlan.defaultLimit
        cinematicSpeedEnabled = currentCut?.cinematic.speedEnabled ?? edits.cinematicSpeedEnabled ?? true
        pointPicker = nil
        refreshPlateCover()
        editBaseline = projectSnapshot
    }

    private var projectSnapshot: ProjectSnapshot {
        ProjectSnapshot(frameIndex: frameIndex, edits: .init(
            selection: selection.map(PixelRect.init), shapedSelection: subjectSelection, selectionShape: selectionShape,
            correctingFrame: correctingFrame, tracking: cuts.isEmpty ? result : nil,
            masks: plateMasks, cover: plateCover, privacyAnalysis: privacySettings, trackingMode: trackingMode,
            autoRecoverSubject: autoRecoverSubject, lockEnabled: isSubjectLockEnabled,
            lockStrength: subjectLockStrength, speedEnabled: isApproachBalanceEnabled, speedStrength: approachBalanceStrength,
            speedMode: speedAnalysisMode, speedEvidence: cuts.isEmpty ? speedEvidence : nil,
            speedEngineUsed: cuts.isEmpty ? speedEngineUsed : nil, blur: motionBlur,
            zoom: previewZoom, edges: stabilizationEdges, framing: framing, cameraMotion: cameraMotion,
            cameraEnabled: isCameraStabilizationEnabled, cameraStrength: cameraStrength, trim: cuts.isEmpty ? trim : nil,
            cinematic: cuts.isEmpty ? cinematic : nil, cinematicEnabled: cuts.isEmpty ? isCinematicEnabled : nil,
            cinematicZoomLimit: cuts.isEmpty ? cinematicZoomLimit : nil, cinematicSpeedEnabled: cuts.isEmpty ? cinematicSpeedEnabled : nil,
            cinematicTarget: cuts.isEmpty ? cinematicTarget : nil, cuts: cuts.isEmpty ? nil : recordedCuts,
            timelineEnabled: timelineEnabled, tailGap: tailGap,
            sourceLooks: sourceLooks.merging([TimelineSource.key(currentSourceID): currentLook]) { _, current in current }
        ), activeCutID: activeCutID, media: timelineMedia, primaryMedia: primaryMedia,
           playheadGap: playheadGap.map(MediaTimestamp.init))
    }

    private var cutLook: CutSegment.Look {
        .init(lockEnabled: isSubjectLockEnabled, lockStrength: subjectLockStrength,
              speedEnabled: isApproachBalanceEnabled, speedStrength: approachBalanceStrength,
              speedMode: speedAnalysisMode, speedEvidence: speedEvidence, speedEngineUsed: speedEngineUsed,
              zoom: previewZoom, edges: stabilizationEdges, blur: motionBlur)
    }

    private func applyCutLook(_ look: CutSegment.Look) {
        isSubjectLockEnabled = look.lockEnabled
        subjectLockStrength = look.lockStrength
        isApproachBalanceEnabled = look.speedEnabled
        approachBalanceStrength = look.speedStrength
        speedAnalysisMode = look.speedMode
        speedEvidence = look.speedEvidence
        speedEngineUsed = look.speedEngineUsed
        previewZoom = look.zoom
        stabilizationEdges = look.edges
        motionBlur = look.blur
    }

    private func prepareSpeed(_ evidence: TrackingResult?, in clip: VideoClip) async throws -> TrackingPreview? {
        guard let evidence else { return nil }
        return try await TrackingPreview.prepare(result: evidence, geometry: clip.geometry)
    }

    private var cinematicSettings: CutSegment.Cinematic {
        .init(target: cinematicTarget, edit: cinematic, enabled: isCinematicEnabled,
              zoomLimit: cinematicZoomLimit, speedEnabled: cinematicSpeedEnabled)
    }

    private var recordedCuts: [CutSegment] {
        guard let index = cuts.firstIndex(where: { $0.id == activeCutID }), let activeTrim, let clip else { return cuts }
        var updated = cuts
        updated[index].trim = activeTrim
        let timeRange = activeTrim.timeRange(in: clip)
        updated[index].duration = MediaTimestamp(timeRange.duration)
        updated[index].sourceStart = MediaTimestamp(timeRange.start)
        updated[index].tracking = result
        updated[index].cinematic = cinematicSettings
        updated[index].look = cutLook
        for index in updated.indices where updated[index].look == nil { updated[index].look = legacyCutLook }
        return updated
    }

    private func scheduleProjectSave(recordEdit: Bool = true) {
        guard !applyingProject else { return }
        if recordEdit {
            pendingEdit = projectSnapshot
            editTask?.cancel()
            editTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(320)) } catch { return }
                self?.commitPendingEdit()
            }
        } else {
            commitPendingEdit()
            editBaseline = projectSnapshot
        }
        guard currentProject != nil else { return }
        projectSaveTask?.cancel()
        projectSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled else { return }
            await self?.saveProject()
        }
    }

    private func commitPendingEdit() {
        editTask?.cancel()
        editTask = nil
        guard let next = pendingEdit else { return }
        pendingEdit = nil
        if let editBaseline, editBaseline.edits != next.edits {
            timelineUndo.append(editBaseline)
            if timelineUndo.count > 24 { timelineUndo.removeFirst() }
            timelineRedo.removeAll()
        }
        editBaseline = next
    }

    func flushProject() async {
        commitPendingEdit()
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
        guard canSelect, let preview = originalPreview ?? preview else { return }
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
        guard canCorrectTracking, let clip, let result = activeTrackingResult else { return }
        correctingFrame = frameIndex
        if subjectSelection == nil, let sample = result.samples.last(where: { $0.frameIndex <= frameIndex && $0.bounds != nil }) {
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
        guard !isBusy, clip != nil else { return }
        commitPendingEdit()
        if isSequencePlaying { pause() }
        playheadGap = nil
        let range = editableFrames
        let target = min(range.upperBound, max(range.lowerBound, index))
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
        loadPreview(coalesce: true)
        scheduleProjectSave(recordEdit: false)
    }

    func stepFrame(by amount: Int) {
        guard !isBusy else { return }
        let next = frameIndex + amount
        let limit = timelineEnabled ? keptFrames : editableFrames
        if limit.contains(next) || !limit.contains(frameIndex) { seek(to: next); return }
        guard let index = cuts.firstIndex(where: { $0.id == activeCutID }), cuts.indices.contains(index + amount) else { return }
        pause()
        cuts = recordedCuts
        let adjacent = cuts[index + amount]
        activateCut(adjacent, at: amount < 0 ? adjacent.trim.last : adjacent.trim.first)
    }

    func canStepFrame(by amount: Int) -> Bool {
        if editableFrames.contains(frameIndex + amount) { return true }
        guard let index = cuts.firstIndex(where: { $0.id == activeCutID }) else { return false }
        return cuts.indices.contains(index + amount)
    }

    func frame(at boundary: ClipTrim.Boundary) -> Int {
        let range = keptFrames
        return boundary == .start ? range.lowerBound : range.upperBound
    }

    func allowedTrimFrames(for boundary: ClipTrim.Boundary) -> ClosedRange<Int> {
        guard let clip, let activeTrim else { return 0...0 }
        return activeTrim.allowedFrames(for: boundary, in: clip.frames, within: currentCut?.bounds)
    }

    func trimAtPlayhead(_ boundary: ClipTrim.Boundary) {
        guard allowedTrimFrames(for: boundary).contains(frameIndex) else { return }
        setTrimBoundary(boundary, to: frameIndex, reveal: false)
    }

    func setTrimBoundary(_ boundary: ClipTrim.Boundary, to index: Int, reveal: Bool = true) {
        guard !isBusy, let clip, let activeTrim else { return }
        pause()
        let updated = activeTrim.setting(boundary, to: index, in: clip.frames, within: currentCut?.bounds)
        guard updated != activeTrim else { return }
        rememberTimeline()
        trim = updated
        cuts = recordedCuts
        scheduleProjectSave()
        if reveal { seek(to: frame(at: boundary)) }
        status = "남길 프레임 \(updated.first + 1)–\(updated.last + 1)"
    }

    func clearTrim() {
        guard !isBusy else { return }
        pause()
        rememberTimeline()
        trim = currentCut?.bounds
        cuts = recordedCuts
        status = currentCut == nil ? "영상 전체 구간을 사용합니다." : "이 컷의 전체 구간을 사용합니다."
        scheduleProjectSave()
    }

    func splitAtPlayhead() {
        guard canSplitAtPlayhead, let clip, let activeTrim else { return }
        let splitFrame = frameIndex
        pause()
        let previous = EditSequence(cuts: [CutSegment(id: provisionalCutID, bounds: .entire(clip.frames), trim: activeTrim, tracking: result,
                                                     cinematic: cinematicSettings)], tailGap: tailGap)
        rememberTimeline(fallback: previous)
        var next = recordedCuts
        let index = next.firstIndex { $0.id == activeCutID } ?? 0
        guard next.indices.contains(index), let split = next[index].split(before: splitFrame, in: clip.frames) else { return }
        var left = split.left
        var right = split.right
        left.duration = MediaTimestamp(left.trim.timeRange(in: clip).duration)
        right.duration = MediaTimestamp(right.trim.timeRange(in: clip).duration)
        left.sourceStart = MediaTimestamp(left.trim.timeRange(in: clip).start)
        right.sourceStart = MediaTimestamp(right.trim.timeRange(in: clip).start)
        next.replaceSubrange(index...index, with: [left, right])
        cuts = next
        activateCut(right, recordEdit: true)
        status = "\(splitFrame + 1)번 프레임 앞에서 나눴습니다."
    }

    func selectCut(_ id: UUID) {
        guard id != activeCutID || playheadGap != nil, !isBusy, let next = cuts.first(where: { $0.id == id }) else { return }
        commitPendingEdit()
        pause()
        cuts = recordedCuts
        activateCut(next)
        if let index = cuts.firstIndex(where: { $0.id == id }) { status = "컷 \(index + 1)을 열었습니다." }
    }

    func addTimelineMedia(_ urls: [URL]) async {
        guard let project = currentProject, !isBusy else { return }
        pause()
        isImporting = true
        defer { isImporting = false }
        for url in urls {
            do {
                let media = try await MediaImport.open(url)
                let entry = TimelineSource(clip: media)
                _ = try await projectsStore.addMedia(id: project.id, source: media.source.url, media: entry)
                timelineMedia.append(entry)
            } catch is CancellationError { break }
            catch { showError(error) }
        }
        await flushProject()
    }

    func timelineSource(_ id: UUID?) -> TimelineSource? {
        id == nil ? primaryMedia : timelineMedia.first { $0.id == id }
    }

    func relinkTimelineMedia(_ sourceID: UUID?, from url: URL) async {
        guard !isBusy, let project = currentProject, let metadata = timelineSource(sourceID) else { return }
        pause()
        isImporting = true
        do {
            let replacement = try await MediaImport.open(url)
            let next = TimelineSource(clip: replacement)
            guard next.width == metadata.width, next.height == metadata.height, next.frameCount == metadata.frameCount,
                  next.duration.time == metadata.duration.time, next.hasAudio == metadata.hasAudio,
                  next.firstTime?.time == metadata.firstTime?.time else { throw MediaError.invalidFrameTiming }
            if let retained = try? await timelineURL(sourceID), FileManager.default.fileExists(atPath: retained.path) {
                let existing = try await MediaImport.openProjectMedia(retained)
                guard existing.frames.timestamps == replacement.frames.timestamps else { throw MediaError.invalidFrameTiming }
            }
            try await projectsStore.relinkMedia(id: project.id, media: sourceID == nil ? nil : metadata, replacement: replacement.source.url)
            sourceCache.removeValue(forKey: TimelineSource.key(sourceID))
            isImporting = false
            if sourceID == currentSourceID { _ = await openProject(project) }
            status = "원본 영상을 다시 연결했습니다."
        } catch {
            isImporting = false
            showError(error)
        }
    }

    func timelineURL(_ id: UUID?) async throws -> URL {
        if let clip, currentSourceID == id { return clip.asset.url }
        if let project = currentProject {
            if id == nil { return try await projectsStore.sourceURL(id: project.id, media: nil) }
            if let media = timelineSource(id) { return try await projectsStore.sourceURL(id: project.id, media: media) }
        }
        if id == nil, let projectURL { return projectURL }
        throw MediaError.unreadable
    }

    func insertTimelineMedia(_ id: UUID?, before target: UUID? = nil) {
        guard !isBusy, let source = timelineSource(id), source.frameCount > 0 else { return }
        pause()
        rememberTimeline()
        let range = ClipTrim(first: 0, last: source.frameCount - 1)
        let insertion = CutSegment(bounds: range, trim: range, sourceID: id, duration: source.duration, sourceStart: source.firstTime)
        var updated = recordedCuts
        let index = updated.firstIndex { $0.id == target } ?? updated.count
        updated.insert(insertion, at: index)
        cuts = updated
        activateCut(insertion, recordEdit: true)
    }

    func moveTimelineCut(_ id: UUID, before target: UUID?) {
        guard !isBusy, id != target, cuts.contains(where: { $0.id == id }) else { return }
        pause()
        rememberTimeline()
        var sequence = editSequence
        sequence.move(id, before: target)
        cuts = sequence.cuts
        tailGap = sequence.tailGap
        scheduleProjectSave()
    }

    func duplicateTimelineCut() {
        guard !isBusy, hasTimelineSelection, clip != nil else { return }
        pause()
        rememberTimeline()
        guard let id = activeCutID else { return }
        var sequence = editSequence
        guard let copy = sequence.duplicate(id), let cut = sequence.cuts.first(where: { $0.id == copy }) else { return }
        cuts = sequence.cuts
        activateCut(cut, recordEdit: true)
    }

    func deleteTimelineCut(ripple: Bool) {
        guard !isBusy, hasTimelineSelection, clip != nil else { return }
        pause()
        rememberTimeline()
        guard let id = activeCutID, let index = cuts.firstIndex(where: { $0.id == id }) else { return }
        var sequence = editSequence
        sequence.remove(id, ripple: ripple)
        cuts = sequence.cuts
        tailGap = sequence.tailGap
        if cuts.isEmpty { clearTimelineSelection() }
        else { activateCut(cuts[min(index, cuts.count - 1)], recordEdit: true) }
    }

    func renameSelectedCut(_ text: String) {
        guard !isBusy, hasTimelineSelection, clip != nil else { return }
        let cleaned = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        let newName = cleaned.isEmpty ? nil : cleaned
        guard currentCut?.name != newName else { return }
        rememberTimeline()
        guard let activeCutID else { return }
        cuts = recordedCuts.map { cut in
            guard cut.id == activeCutID else { return cut }
            var renamed = cut
            renamed.name = newName
            return renamed
        }
        scheduleProjectSave()
    }

    private func clearTimelineSelection() {
        activeCutID = nil
        subjectSelection = nil
        correctingFrame = nil
        cinematicSelectionDraft = nil
        result = nil
        trackingPreview = nil
        cinematic = nil
        cinematicTarget = nil
        cinematicTracking = nil
        isCinematicEnabled = false
        trim = nil
        scheduleProjectSave()
    }

    var timelinePlayhead: CMTime {
        if let playheadGap { return playheadGap }
        guard let time = currentTime else { return .zero }
        guard let clip else { return .zero }
        guard let entry = editSequence.placements.first(where: { $0.id == activeCutID }) else {
            let start = activeTrim?.timeRange(in: clip).start ?? clip.frames.timestamps[0]
            return max(.zero, CMTimeSubtract(time, start))
        }
        let trimStart = entry.cut.trim.timeRange(in: clip).start
        return CMTimeAdd(entry.start, min(entry.duration, max(.zero, CMTimeSubtract(time, trimStart))))
    }

    func seekTimeline(to time: CMTime) {
        guard !isBusy, time.isNumeric, let clip else { return }
        commitPendingEdit()
        pause()
        if !timelineEnabled {
            let start = activeTrim?.timeRange(in: clip).start ?? clip.frames.timestamps[0]
            seek(to: clip.frames.index(atOrBefore: CMTimeAdd(time, start)))
            return
        }
        guard let placement = editSequence.placements.first(where: { time >= $0.start && time < $0.end }) else {
            playheadGap = min(editSequence.duration, max(.zero, time))
            scheduleProjectSave(recordEdit: false)
            return
        }
        let offset = CMTimeSubtract(time, placement.start)
        if placement.id != activeCutID {
            cuts = recordedCuts
            activateCut(placement.cut, at: nil, offset: offset)
        } else {
            let destination = CMTimeAdd(placement.cut.trim.timeRange(in: clip).start, offset)
            seek(to: clip.frames.index(atOrBefore: destination))
        }
    }

    func trimInTimeline(_ boundary: ClipTrim.Boundary, by seconds: Double, snapTolerance: Double) {
        guard !isBusy, let clip, seconds.isFinite else { return }
        let current = frame(at: boundary)
        let allowed = allowedTrimFrames(for: boundary)
        let time = clip.frames.timestamps[current].seconds + seconds
        if timelineSnapping {
            let stops = [frameIndex, allowed.lowerBound, allowed.upperBound].filter { allowed.contains($0) }
            if let nearest = stops.min(by: { abs(clip.frames.timestamps[$0].seconds - time) < abs(clip.frames.timestamps[$1].seconds - time) }),
               abs(clip.frames.timestamps[nearest].seconds - time) <= snapTolerance {
                setTrimBoundary(boundary, to: nearest)
                return
            }
        }
        let target = CMTime(seconds: time, preferredTimescale: 600_000)
        let lower = clip.frames.index(atOrBefore: target)
        let upper = min(lower + 1, clip.frames.timestamps.count - 1)
        let index = abs(clip.frames.timestamps[lower].seconds - time) <= abs(clip.frames.timestamps[upper].seconds - time) ? lower : upper
        setTrimBoundary(boundary, to: index)
    }

    private func rememberTimeline(fallback: EditSequence? = nil) {
        commitPendingEdit()
        editBaseline = projectSnapshot
        if !timelineEnabled, let clip, let trim = activeTrim {
            let current = fallback?.cuts.first ?? CutSegment(id: provisionalCutID, bounds: .entire(clip.frames), trim: trim, tracking: result,
                                                              cinematic: cinematicSettings, sourceID: currentSourceID)
            cuts = [current]
            activeCutID = current.id
            self.trim = trim
            timelineEnabled = true
        }
    }

    func undoTimelineEdit() {
        guard canUndoTimeline else { return }
        commitPendingEdit()
        guard let previous = timelineUndo.popLast() else { return }
        restoreEdit(previous, undoing: true)
    }

    func redoTimelineEdit() {
        guard canRedoTimeline, let next = timelineRedo.popLast() else { return }
        restoreEdit(next, undoing: false)
    }

    private func restoreEdit(_ snapshot: ProjectSnapshot, undoing: Bool) {
        pause()
        projectSaveTask?.cancel()
        let previous = projectSnapshot
        isOpeningCut = true
        Task {
            defer { isOpeningCut = false }
            do {
                let cut = snapshot.edits.cuts?.first { $0.id == snapshot.activeCutID }
                let sourceID = cut?.sourceID
                let source: VideoClip
                if sourceID == currentSourceID, let clip { source = clip }
                else { source = try await MediaImport.openProjectMedia(timelineURL(sourceID)) }
                let tracked = try await prepareSpeed(cut?.tracking ?? snapshot.edits.tracking, in: source)
                let cinematic = try await prepareSpeed((cut?.cinematic.edit ?? snapshot.edits.cinematic)?.subject, in: source)
                let speed = try await prepareSpeed(cut?.look?.speedEvidence ?? snapshot.edits.speedEvidence, in: source)
                let primaryURL = projectURL
                install(source, project: currentProject, snapshot: snapshot, motion: tracked, cinematicPreview: cinematic,
                        speedMotion: speed, primaryURL: primaryURL, restoreHistory: true)
                if undoing { timelineRedo.append(previous) } else { timelineUndo.append(previous) }
                scheduleProjectSave(recordEdit: false)
                status = undoing ? "이전 편집으로 되돌렸습니다." : "편집을 다시 적용했습니다."
            } catch {
                if undoing { timelineUndo.append(snapshot) } else { timelineRedo.append(snapshot) }
                showError(error)
            }
        }
    }

    private func activateCut(_ cut: CutSegment, at sourceFrame: Int? = nil, offset: CMTime? = nil,
                             autoplay: Bool = false, recordEdit: Bool = false) {
        guard let clip else { return }
        if currentSourceID != cut.sourceID {
            isOpeningCut = true
            sourceLooks[TimelineSource.key(currentSourceID)] = currentLook
            let key = TimelineSource.key(cut.sourceID)
            Task {
                do {
                    let source: VideoClip
                    if let cached = sourceCache[key] { source = cached }
                    else {
                        let url = try await timelineURL(cut.sourceID)
                        source = try await MediaImport.openProjectMedia(url)
                    }
                    if sourceCache.count >= 3 { sourceCache = [TimelineSource.key(currentSourceID): clip] }
                    sourceCache[key] = source
                    currentSourceID = cut.sourceID
                    self.clip = source
                    let item = AVPlayerItem(asset: source.asset)
                    item.audioTimePitchAlgorithm = .timeDomain
                    player.replaceCurrentItem(with: item)
                    previewCache.removeAllObjects()
                    let look = sourceLooks[key] ?? .init()
                    privacySelection = nil
                    privacyDrawing = nil
                    plateMasks = look.masks
                    cameraMotion = look.camera
                    applyingProject = true
                    isCameraStabilizationEnabled = look.cameraEnabled
                    framing = look.framing
                    installCut(cut, in: source, at: sourceFrame, offset: offset, autoplay: autoplay, recordEdit: recordEdit)
                } catch {
                    isOpeningCut = false
                    if autoplay { pause() }
                    status = "원본 영상을 열 수 없습니다. \(error.localizedDescription)"
                }
            }
        } else {
            installCut(cut, in: clip, at: sourceFrame, offset: offset, autoplay: autoplay, recordEdit: recordEdit)
        }
    }

    private func installCut(_ cut: CutSegment, in clip: VideoClip, at sourceFrame: Int?, offset: CMTime?,
                            autoplay: Bool, recordEdit: Bool) {
        applyingProject = true
        activeCutID = cut.id
        playheadGap = nil
        let kept = cut.trim.indices(in: clip.frames)
        let requested = offset.map { clip.frames.index(atOrBefore: CMTimeAdd(clip.frames.timestamps[kept.lowerBound], $0)) }
        frameIndex = min(kept.upperBound, max(kept.lowerBound, sourceFrame ?? requested ?? kept.lowerBound))
        trim = cut.trim
        subjectSelection = nil
        correctingFrame = nil
        pointPicker = nil
        cinematicSelectionDraft = nil
        result = cut.tracking
        trackingPreview = nil
        cinematic = cut.cinematic.edit
        cinematicTarget = cut.cinematic.target
        cinematicTracking = nil
        isCinematicEnabled = cut.cinematic.enabled
        cinematicZoomLimit = cut.cinematic.zoomLimit
        cinematicSpeedEnabled = cut.cinematic.speedEnabled
        applyCutLook(cut.look ?? legacyCutLook)
        speedPreview = nil
        applyingProject = false
        previewCache.removeAllObjects()
        loadPreview()
        scheduleProjectSave(recordEdit: recordEdit)

        if cut.tracking != nil || cut.cinematic.edit?.subject != nil || speedEvidence != nil {
            isOpeningCut = true
            Task {
                defer {
                    isOpeningCut = false
                    if autoplay && isSequencePlaying { togglePlayback() }
                }
                do {
                    if let result = cut.tracking {
                        trackingPreview = try await TrackingPreview.prepare(result: result, geometry: clip.geometry)
                    }
                    if let subject = cut.cinematic.edit?.subject {
                        cinematicTracking = try await TrackingPreview.prepare(result: subject, geometry: clip.geometry)
                    }
                    speedPreview = try await prepareSpeed(speedEvidence, in: clip)
                    if motionBlur.enabled { refreshPlateCover() }
                } catch {
                    status = "컷의 추적 결과를 읽지 못했습니다. 피사체를 다시 분석하세요."
                }
            }
        } else {
            isOpeningCut = false
            if autoplay && isSequencePlaying { togglePlayback() }
        }
    }

    func playKeptRange() {
        if transportPlaying { pause(); return }
        guard !isBusy, cinematicSelectionDraft == nil, clip != nil else { return }
        pause()
        seek(to: keptFrames.lowerBound)
        togglePlayback()
    }

    func toggleSequencePlayback() {
        if isPlaying || isSequencePlaying { pause(); return }
        guard !isBusy, hasTimelineSelection, cinematicSelectionDraft == nil else { return }
        guard timelineEnabled else { togglePlayback(); return }
        isSequencePlaying = true
        guard let gap = playheadGap else { togglePlayback(); return }
        let sequence = editSequence
        if let next = sequence.placements.first(where: { $0.start >= gap }) {
            playGap(from: gap, until: next.start, then: next.cut)
        } else if gap < sequence.duration {
            playGap(from: gap, until: sequence.duration, then: nil)
        } else if let first = sequence.placements.first {
            playGap(from: .zero, until: first.start, then: first.cut)
        } else { isSequencePlaying = false }
    }

    func toggleTransport(sequence: Bool) {
        if transportPlaying { pause() }
        else if sequence { toggleSequencePlayback() }
        else { togglePlayback() }
    }

    private func finishPlaybackRange() {
        guard isSequencePlaying, let id = activeCutID,
              let index = cuts.firstIndex(where: { $0.id == id }) else { seek(to: keptFrames.upperBound); return }
        cuts = recordedCuts
        stopPlayback()
        let sequence = editSequence
        let finished = sequence.placements[index].end
        if sequence.placements.indices.contains(index + 1) {
            let next = sequence.placements[index + 1]
            playGap(from: finished, until: next.start, then: next.cut)
        } else if sequence.duration > finished {
            playGap(from: finished, until: sequence.duration, then: nil)
        } else {
            isSequencePlaying = false
            seek(to: keptFrames.upperBound)
            loadPreview()
        }
    }

    private func playGap(from start: CMTime, until end: CMTime, then cut: CutSegment?) {
        let wait = CMTimeSubtract(end, start).seconds
        guard wait.isFinite, wait > 0 else {
            if let cut { activateCut(cut, autoplay: true) }
            return
        }
        playheadGap = start
        gapClock = (start, Date())
        gapPlayback = Task {
            do { try await Task.sleep(for: .seconds(wait)) }
            catch { return }
            guard isSequencePlaying else { return }
            gapClock = nil
            if let cut { activateCut(cut, autoplay: true) }
            else { isSequencePlaying = false; playheadGap = end }
        }
    }

    func togglePlayback() {
        if isPlaying {
            pause()
            return
        }
        guard !isBusy, hasTimelineSelection, cinematicSelectionDraft == nil, let clip, let currentTime else { return }
        subjectSelection = nil
        correctingFrame = nil
        pointPicker = nil
        let kept = keptFrames
        let start = clip.frames.timestamps[kept.lowerBound]
        let target = kept.contains(frameIndex) && (frameIndex != kept.upperBound || kept.count == 1) ? currentTime : start
        player.currentItem?.forwardPlaybackEndTime = trim?.timeRange(in: clip).end ?? .invalid
        refreshPlaybackComposition()
        isPlaying = true
        isSeekingForPlayback = true
        previewTask?.cancel()
        playbackTask = Task {
            let reached = await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            guard !Task.isCancelled, isPlaying else { return }
            isSeekingForPlayback = false
            if reached {
                let rate = approachRate(at: target)
                player.defaultRate = rate
                player.play()
                playbackRate = rate
                syncPlaybackTime()
            } else {
                pause()
                status = "이 위치에서 재생을 시작하지 못했습니다. 프레임 확인 후 다시 재생하세요."
            }
        }
    }

    func syncPlaybackTime() {
        if let gapClock {
            playheadGap = CMTimeAdd(gapClock.time, CMTime(seconds: Date().timeIntervalSince(gapClock.started), preferredTimescale: 600))
            return
        }
        guard isPlaying, player.rate > 0, let clip else { return }
        let time = player.currentTime()
        guard time.isNumeric else { return }
        if let trim, time >= trim.timeRange(in: clip).end {
            finishPlaybackRange()
            return
        }
        let kept = keptFrames
        let index = min(kept.upperBound, max(kept.lowerBound, clip.frames.index(atOrBefore: time)))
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
        return speedSubject?.playbackRate(at: time, strength: effectiveSpeedStrength, mode: speedAnalysisMode) ?? 1
    }

    func toggleSpeedPreview() {
        guard !isBusy, hasTimelineSelection else { return }
        if activeCinematicPlan == nil { isApproachBalanceEnabled.toggle() }
        else { cinematicSpeedEnabled.toggle() }
    }

    func analyzeSpeed() {
        guard let clip, !isBusy, hasTimelineSelection, playheadGap == nil else { return }
        let range = keptFrames
        let seed: SubjectSelection
        let start: Int
        if let selection = subjectSelection, range.contains(frameIndex) {
            seed = selection
            start = frameIndex
        } else if let target = cinematicTarget, range.contains(target.frameIndex) {
            seed = target.selection
            start = target.frameIndex
        } else if let sample = activeTrackingResult?.samples.first(where: { range.contains($0.frameIndex) && $0.bounds != nil }),
                  let bounds = sample.bounds {
            seed = sample.outline.flatMap { SubjectSelection(trackedOutline: $0.map(clip.geometry.displayPoint(fromSourcePixels:))) }
                ?? SubjectSelection(shape: .rectangle, bounds: clip.geometry.displayRect(fromSourcePixels: bounds.rect).intersection(ViewportTransform.bounds))
            start = sample.frameIndex
        } else {
            status = "속도를 측정할 피사체 영역을 미리보기에서 지정하세요."
            return
        }
        guard start < range.upperBound, !seed.bounds.isEmpty else {
            status = "컷의 앞쪽 프레임에서 피사체를 지정하세요."
            return
        }
        pause()
        let engine = speedEngine
        let mode = speedAnalysisMode
        commitPendingEdit()
        speedProgress = TrackingProgress(processed: 0, total: range.upperBound - start + 1)
        status = "\(engine.title) · 속도 분석 준비 중"
        speedTask = Task {
            defer { speedTask = nil; speedProgress = nil }
            do {
                let (measured, used) = try await CinematicTracker.analyze(clip: clip, start: start, end: range.upperBound,
                    selection: seed, requested: engine, autoRecover: true) { _, progress in self.speedProgress = progress }
                let preview = try await TrackingPreview.prepare(result: measured, geometry: clip.geometry)
                try Task.checkCancellation()
                guard preview.canBalanceApproach(in: mode) else {
                    status = "보정에 필요한 크기 변화가 부족합니다. 기존 속도 설정을 유지했습니다."
                    return
                }
                speedEvidence = measured
                speedEngineUsed = used
                speedPreview = preview
                if activeCinematicPlan == nil { isApproachBalanceEnabled = true } else { cinematicSpeedEnabled = true }
                scheduleProjectSave()
                status = "\(used.title) 측정값으로 속도 보정을 적용했습니다."
            } catch is CancellationError { status = "속도 분석을 취소했습니다." }
            catch { showError(error) }
        }
    }

    func cancelSpeedAnalysis() { speedTask?.cancel() }

    func clearSpeedAnalysis() {
        guard !isBusy else { return }
        speedEvidence = nil
        speedEngineUsed = nil
        speedPreview = nil
        scheduleProjectSave()
        updatePreviewSpeed()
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
        let highQuality = prefersBackgroundStabilization
        cameraProgress = TrackingProgress(processed: 0, total: clip.frames.timestamps.count)
        cameraTask = Task {
            defer { cameraProgress = nil; cameraTask = nil }
            do {
                let result = try await CameraStabilization.analyze(clip: clip, useBackgroundFeatures: highQuality) { self.cameraProgress = $0 }
                try Task.checkCancellation()
                cameraMotion = result
                isCameraStabilizationEnabled = true
                pointPicker = nil
                if motionBlur.enabled { refreshPlateCover() }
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
        guard let clip, hasTimelineSelection, playheadGap == nil, !isBusy, cinematicSelectionDraft == nil, canAnalyzeCinematicTarget else { return }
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
        let engine = cinematicEngine
        let project = currentProject?.id
        let source = currentSourceID.flatMap { timelineSource($0) }
        let reusePasses = reuseAnalysisPasses && project != nil
        let pipeline = analysisQuality == .custom && analysisStages.isEmpty && !unlimitedAnalysis && !reusePasses ? nil : cinematicPipeline
        let recover = autoRecoverSubject
        let analysisFrames = currentCut == nil ? nil : kept
        cinematicStage = .subject
        cinematicProgress = TrackingProgress(processed: 0, total: analysisFrames?.count ?? clip.frames.timestamps.count)
        pointPicker = nil
        cinematicTask = Task {
            defer { cinematicTask = nil; cinematicProgress = nil; cinematicStage = nil; cinematicAnalyzingEngine = nil }
            do {
                let image = seed == nil ? (try? await PreviewFrame.image(in: clip, at: sourceTime)) : nil
                try Task.checkCancellation()
                let checkpoint: (URL, URL)?
                if reusePasses, let project {
                    let directory = await projectsStore.analysisDirectory(id: project)
                    checkpoint = (directory, try await projectsStore.sourceURL(id: project, media: source))
                } else {
                    checkpoint = nil
                }
                let (edit, motion) = try await CinematicEdit.analyze(clip: clip, startFrame: seedIndex, selection: seed,
                                                                   preview: image, requireSubject: manualTarget != nil,
                                                                   framing: composition, frames: analysisFrames, engine: engine, autoRecover: recover,
                                                                   pipeline: pipeline,
                                                                   checkpointSource: checkpoint,
                                                                   engineProgress: { self.cinematicAnalyzingEngine = $0 }) { stage, progress in
                    self.cinematicStage = stage
                    self.cinematicProgress = progress
                }
                try Task.checkCancellation()
                cinematic = edit
                cinematicTracking = motion
                isCinematicEnabled = true
                if motionBlur.enabled { refreshPlateCover() }
                status = motion == nil ? "시네마틱 배경 안정화를 적용했습니다." : "시네마틱 추적과 안정화를 적용했습니다."
            } catch is CancellationError {
                status = "시네마틱 분석을 취소했습니다."
            } catch { showError(error) }
        }
    }

    func cancelCinematic() { cinematicTask?.cancel() }

    func playbackEnded(_ notification: Notification) {
        guard isPlaying, !isSeekingForPlayback, let clip, let item = notification.object as? AVPlayerItem,
              item === player.currentItem, player.currentTime() >= clip.frames.timestamps[keptFrames.upperBound] else { return }
        finishPlaybackRange()
    }

    func playbackFailed(_ notification: Notification) {
        guard isPlaying, !isSeekingForPlayback, let item = notification.object as? AVPlayerItem, item === player.currentItem else { return }
        pause()
        let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error ?? MediaError.unreadable
        status = "재생 중단 · \(error.localizedDescription)"
    }

    func pause() {
        isSequencePlaying = false
        gapPlayback?.cancel()
        gapPlayback = nil
        gapClock = nil
        guard isPlaying else { return }
        syncPlaybackTime()
        guard isPlaying else { return }
        stopPlayback()
        loadPreview()
        scheduleProjectSave(recordEdit: false)
    }

    private func stopPlayback() {
        playbackTask?.cancel()
        playbackTask = nil
        isSeekingForPlayback = false
        isPlaying = false
        player.pause()
        playbackRate = 1
        player.currentItem?.cancelPendingSeeks()
    }

    func retryPreview() { loadPreview() }

    private func loadPreview(coalesce: Bool = false) {
        previewTask?.cancel()
        previewError = nil
        guard let clip, let currentTime else { return }
        let key = NSNumber(value: frameIndex)
        if let cached = previewCache.object(forKey: key) {
            originalPreview = cached.original
            preview = cached.edited
            previewLoading = false
            return
        }
        preview = nil
        originalPreview = nil
        let masks = plateMasks?.masks(at: frameIndex) ?? []
        let layers = plateMasks?.layers(at: frameIndex) ?? []
        let cover = plateCover
        let quality = previewQuality
        let effect = movieAppearance.blurEffect
        let spacing = MotionBlurEffect.spacing(at: frameIndex, in: clip.frames.timestamps)
        previewLoading = true
        previewTask = Task {
            do {
                if coalesce { try await Task.sleep(for: .milliseconds(35)) }
                let original = try await PreviewFrame.image(in: clip, at: currentTime, quality: quality)
                let masked = try await PreviewFrame.applyingPrivacy(to: original, masks: masks, cover: cover, layers: layers,
                                                                  sourceSize: clip.geometry.displaySize)
                guard !Task.isCancelled else { return }
                let edited = await PreviewFrame.applyingBlur(to: masked, effect: effect, at: currentTime, spacing: spacing)
                guard !Task.isCancelled else { return }
                let images = CachedPreview(original: original, edited: edited)
                previewCache.setObject(images, forKey: key, cost: images.bytes)
                originalPreview = original
                preview = edited
            } catch {
                guard !Task.isCancelled else { return }
                previewError = error.localizedDescription
            }
            previewLoading = false
        }
    }

    func beginTracking() {
        guard canSelect, let clip, let subjectSelection else { return }
        trackSubject(clip: clip, region: subjectSelection, start: frameIndex,
                     prefix: correctingFrame == frameIndex ? activeTrackingResult : nil)
    }

    private var extensionAnchor: TrackSample? {
        guard autoRecoverSubject, let result, result.termination == .targetLost else { return nil }
        let range = editableFrames
        let confirmed = result.samples.reversed().filter { $0.bounds != nil && range.contains($0.frameIndex) }
        return confirmed.prefix(18).first { ($0.confidence ?? 1) >= 0.60 } ?? confirmed.first
    }

    var canExtendSubjectTracking: Bool {
        !isBusy && !isPlaying && hasTimelineSelection && playheadGap == nil && extensionAnchor != nil
    }

    func extendSubjectTracking() {
        guard canExtendSubjectTracking, let clip, let result, let anchor = extensionAnchor, let bounds = anchor.bounds else { return }
        let displayRect = clip.geometry.displayRect(fromSourcePixels: bounds.rect).intersection(ViewportTransform.bounds)
        guard !displayRect.isEmpty else { return }
        let region = anchor.outline
            .flatMap { SubjectSelection(trackedOutline: $0.map(clip.geometry.displayPoint(fromSourcePixels:))) }
            ?? SubjectSelection(shape: .rectangle, bounds: displayRect)
        trackSubject(clip: clip, region: region, start: anchor.frameIndex, prefix: result, extending: true)
    }

    private func trackSubject(clip: VideoClip, region: SubjectSelection, start: Int,
                              prefix: TrackingResult?, extending: Bool = false) {
        let mode = trackingMode
        let recover = autoRecoverSubject
        let last = keptFrames.upperBound
        guard keptFrames.contains(start) else { status = "남길 구간 안에서 프레임을 선택하세요."; return }
        commitPendingEdit()
        let previousCinema = activeCinematicPlan != nil && prefix != nil ? cinematic : nil
        progress = TrackingProgress(processed: 0, total: last - start + 1)
        status = "선택 영역을 분석하는 중입니다."
        trackingTask = Task {
            defer {
                progress = nil
                trackingTask = nil
            }
            do {
                let tracked = try await TrackingEngine.track(clip: clip, startFrame: start, displayRegion: region.bounds,
                                                              displayOutline: region.trackingOutline, mode: mode, through: last,
                                                              autoRecover: recover) {
                    self.progress = $0
                }
                if extending, let prefix,
                   (tracked.samples.last(where: { $0.bounds != nil })?.frameIndex ?? start)
                    <= (prefix.samples.last(where: { $0.bounds != nil })?.frameIndex ?? start) {
                    status = "같은 피사체를 다시 확인하지 못했습니다. 기존 추적을 보존했습니다."
                    return
                }
                let next = prefix?.replacingSuffix(with: tracked, timestamps: clip.frames.timestamps) ?? tracked
                let motion = try await TrackingPreview.prepare(result: next, geometry: clip.geometry)
                var revisedCinema: CinematicEdit?
                if let previousCinema {
                    status = "수정한 피사체에 맞춰 시네마틱 보정을 계산 중입니다."
                    let camera = try await CameraStabilization.analyze(clip: clip, useBackgroundFeatures: true, excluding: next, frames: keptFrames) {
                        self.progress = $0
                    }
                    let plan = try CinematicPlan.make(clip: clip, tracking: motion, camera: camera, framing: framing)
                    revisedCinema = CinematicEdit(plan: plan, subject: next, manualTarget: previousCinema.manualTarget)
                }
                try Task.checkCancellation()
                if let revisedCinema {
                    cinematic = revisedCinema
                    cinematicTracking = motion
                } else {
                    result = next
                    trackingPreview = motion
                    if prefix != nil {
                        isCameraStabilizationEnabled = false
                        isSubjectLockEnabled = true
                    }
                }
                self.subjectSelection = nil
                correctingFrame = nil
                if motionBlur.enabled { refreshPlateCover() }
                scheduleProjectSave()
                if tracked.recoveredCount > 0 {
                    let end = tracked.termination == .targetLost ? " · 마지막 미추적 구간을 확인하세요." : ""
                    status = "피사체를 \(tracked.recoveredCount)회 다시 찾아 추적을 이어갔습니다.\(end)"
                } else if prefix != nil, tracked.termination == .endOfClip {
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

    enum PrivacyScope: String, CaseIterable, Identifiable {
        case frame = "현재 프레임", cut = "선택한 컷", source = "원본 전체"
        var id: Self { self }
    }

    var privacyObjects: [PrivacyMask] { plateMasks?.objects ?? [] }
    var selectedPrivacyMask: PrivacyMask? { privacyObjects.first { $0.id == privacySelection } }
    var currentPrivacySample: PrivacySample? { selectedPrivacyMask?.sample(at: frameIndex) }
    var canUndoPrivacy: Bool { canUndoTimeline }
    var canRedoPrivacy: Bool { canRedoTimeline }

    private func installPrivacy(_ document: PlateTrackResult, remember: Bool = true, invalidateReview: Bool = true) {
        var next = document
        if invalidateReview { next.invalidateReview() }
        plateMasks = next
        if !privacyObjects.contains(where: { $0.id == privacySelection }) { privacySelection = nil }
        refreshPlateCover()
        scheduleProjectSave(recordEdit: remember)
    }

    func undoPrivacy() { undoTimelineEdit() }
    func redoPrivacy() { redoTimelineEdit() }

    func scanPrivacy(_ kind: PrivacyKind, scope: PrivacyScope, region: PrivacyShape? = nil) {
        guard let clip, !isBusy, hasTimelineSelection, playheadGap == nil else { return }
        pause()
        let range: ClosedRange<Int>
        switch scope {
        case .frame: range = frameIndex...frameIndex
        case .cut: range = keptFrames
        case .source: range = 0...(clip.frames.timestamps.count - 1)
        }
        var analysis = privacySettings
        analysis.roi = region?.bounds
        analysis.roiOutline = region
        let model = PrivacyModel.selected(for: kind)
        let defaultMethod: TrackingMode = kind == .plate ? .opticalFlowPlanar : .vision
        let mode: TrackingMode = TrackingMode.available.contains(defaultMethod) ? defaultMethod : .vision
        let control = PrivacyAnalysisControl()
        privacyControl = control
        plateProgress = TrackingProgress(processed: 0, total: range.count)
        status = "\(model.title) 분석 중"
        plateTask = Task {
            defer {
                plateProgress = nil
                plateTask = nil
                privacyControl = nil
                isPrivacyPaused = false
            }
            do {
                let analysis = try await PrivacyTracker.scan(clip: clip, range: range, model: model, settings: analysis, mode: mode, control: control) {
                    self.plateProgress = $0
                }
                try Task.checkCancellation()
                var document = plateMasks ?? PlateTrackResult()
                document.mergeAnalysis(analysis)
                installPrivacy(document)
                status = (analysis.objects ?? []).isEmpty
                    ? "\(kind.title)을 찾지 못했습니다. 누락된 영역을 확인하세요."
                    : "\(kind.title) \(analysis.objects?.count ?? 0)개 발견 · 내보내기 전에 가림 상태를 확인하세요."
            } catch is CancellationError { status = "가림 분석을 취소했습니다." }
            catch { status = "가림 분석을 완료하지 못했습니다."; showError(error) }
        }
    }

    func createPrivacyMask(_ shape: PrivacyShape, kind: PrivacyKind = .object) {
        guard !isBusy, shape.isDrawable else { return }
        var document = plateMasks ?? PlateTrackResult()
        let mode: TrackingMode = TrackingMode.available.contains(.opticalFlowPlanar) ? .opticalFlowPlanar : .vision
        let mask = PrivacyMask(name: "\(kind.title) \(privacyObjects.count + 1)", kind: kind, trackingMode: mode,
                               samples: [PrivacySample(frame: frameIndex, shape: shape, confidence: nil, state: .manual)])
        document.objects = privacyObjects + [mask]
        privacySelection = mask.id
        privacyDrawing = nil
        installPrivacy(document)
    }

    func updatePrivacy(_ id: UUID, remember: Bool = true, _ edit: (inout PrivacyMask) -> Void) {
        guard !isBusy, var document = plateMasks, var objects = document.objects,
              let index = objects.firstIndex(where: { $0.id == id }) else { return }
        edit(&objects[index])
        document.objects = objects
        installPrivacy(document, remember: remember)
    }

    func editPrivacyShape(_ shape: PrivacyShape) {
        guard let mask = selectedPrivacyMask, !mask.locked, shape.isDrawable else { return }
        let existing = mask.sample(at: frameIndex)?.effect
        let sample = PrivacySample(frame: frameIndex, shape: shape, confidence: nil, state: .manual, effect: existing)
        updatePrivacy(mask.id) { $0.set(sample) }
    }

    func duplicatePrivacy(_ mask: PrivacyMask) {
        guard !isBusy, var document = plateMasks else { return }
        var copy = mask
        copy.id = UUID()
        copy.name += " 복사본"
        document.objects = privacyObjects + [copy]
        privacySelection = copy.id
        installPrivacy(document)
    }

    func deletePrivacy(_ mask: PrivacyMask) {
        guard !isBusy, !mask.locked, var document = plateMasks else { return }
        document.objects = privacyObjects.filter { $0.id != mask.id }
        installPrivacy(document)
    }

    func applyPrivacyEffect(_ effect: PrivacyEffect, kind: PrivacyKind?) {
        guard !isBusy, var document = plateMasks else { return }
        document.objects = privacyObjects.map { original in
            guard !original.locked, kind == nil || original.kind == kind else { return original }
            var mask = original
            mask.effect = effect
            return mask
        }
        installPrivacy(document)
    }

    func jumpPrivacyKeyframe(next: Bool) {
        guard let selectedPrivacyMask else { return }
        let keys = selectedPrivacyMask.samples.filter { $0.state == .manual }
        let selected = next ? keys.first(where: { $0.frame > frameIndex }) : keys.last(where: { $0.frame < frameIndex })
        if let selected { seek(to: selected.frame) }
    }

    func retrackPrivacy(_ direction: PrivacyDirection, betweenKeys: Bool) {
        guard let clip, !isBusy, let object = selectedPrivacyMask, !object.locked,
              var seed = object.sample(at: frameIndex), seed.shape != nil, keptFrames.contains(frameIndex) else { return }
        pause()
        seed.state = .manual
        let limit = keptFrames
        let previous = betweenKeys ? object.samples.last { $0.state == .manual && $0.frame < seed.frame }?.frame : nil
        let following = betweenKeys ? object.samples.first { $0.state == .manual && $0.frame > seed.frame }?.frame : nil
        let range = max(limit.lowerBound, previous ?? limit.lowerBound)...min(limit.upperBound, following ?? limit.upperBound)
        let settings = privacySettings
        let control = PrivacyAnalysisControl()
        privacyControl = control
        plateProgress = TrackingProgress(processed: 0, total: range.count)
        plateTask = Task {
            defer {
                plateProgress = nil
                plateTask = nil
                privacyControl = nil
                isPrivacyPaused = false
            }
            do {
                let tracked = try await PrivacyTracker.retrack(object, seed: seed, in: clip, range: range,
                                                               direction: direction, settings: settings, control: control) { self.plateProgress = $0 }
                try Task.checkCancellation()
                var document = plateMasks ?? PlateTrackResult()
                document.objects = privacyObjects.map { $0.id == tracked.id ? tracked : $0 }
                installPrivacy(document)
                status = "선택한 마스크를 추적했습니다."
            } catch is CancellationError { status = "가림 추적을 취소했습니다." }
            catch { showError(error) }
        }
    }

    func segmentPrivacy() {
        guard let clip, !isBusy, let mask = selectedPrivacyMask, !mask.locked,
              let sample = currentPrivacySample, let shape = sample.shape else { return }
        pause()
        let index = frameIndex
        plateProgress = TrackingProgress(processed: 0, total: 1)
        plateTask = Task {
            defer { plateProgress = nil; plateTask = nil }
            do {
                guard let contour = try await PrivacySegmentation.foreground(in: clip, frame: index, around: shape) else {
                    status = "마스크 중앙에서 전경 객체를 찾지 못했습니다. 대상에 맞춰 영역을 움직여 보세요."
                    return
                }
                try Task.checkCancellation()
                var document = plateMasks ?? PlateTrackResult()
                document.objects = privacyObjects.map { existing in
                    guard existing.id == mask.id else { return existing }
                    var edited = existing
                    edited.set(PrivacySample(frame: index, shape: contour, confidence: nil, state: .manual, effect: sample.effect))
                    return edited
                }
                installPrivacy(document)
                status = "현재 프레임에서 Vision 전경을 다각형으로 저장했습니다."
            } catch is CancellationError { }
            catch { showError(error) }
        }
    }

    func clearPlateMasks() {
        guard !isBusy else { return }
        installPrivacy(PlateTrackResult())
        status = "가림 영역을 초기화했습니다."
    }

    func cancelPlateScan() { plateTask?.cancel() }

    func togglePrivacyPause() {
        guard let control = privacyControl else { return }
        isPrivacyPaused.toggle()
        let pause = isPrivacyPaused
        Task { await control.setPaused(pause) }
    }

    var privacyReviewFrame: Int? {
        guard let document = plateMasks, document.hasDetections || !document.reviewKinds.isEmpty else { return nil }
        return keptFrames.first(where: document.review(at:))
    }

    func jumpPrivacyIssue() {
        guard let document = plateMasks else { return }
        let indices = keptFrames
        let start = min(indices.upperBound, frameIndex + 1)
        if let next = (start...indices.upperBound).first(where: document.needsReview(at:)) ??
            (indices.lowerBound...start).first(where: document.needsReview(at:)) {
            seek(to: next)
        } else { status = "표시된 추적 오류나 미분석 구간이 없습니다." }
    }

    func confirmPrivacyReview() {
        guard !isBusy, var document = plateMasks else { return }
        document.reviewed = (document.reviewed ?? []) + [keptFrames]
        installPrivacy(document, remember: false, invalidateReview: false)
    }

    func hasUnreviewedPrivacy(allSources: Bool) -> Bool {
        if privacyReviewFrame != nil { return true }
        guard allSources else { return false }
        return recordedCuts.contains { cut in
            let key = TimelineSource.key(cut.sourceID)
            let masks = cut.sourceID == currentSourceID ? plateMasks : sourceLooks[key]?.masks
            guard let masks, masks.hasDetections || !masks.reviewKinds.isEmpty else { return false }
            let range = cut.trim.first...max(cut.trim.first, cut.trim.last)
            return range.contains(where: masks.review(at:))
        }
    }

    func refreshPlateCover() {
        previewCache.removeAllObjects()
        refreshPlaybackComposition()
        if !isPlaying { loadPreview() }
    }

    func refreshPlaybackComposition() {
        guard let clip, let item = player.currentItem else { return }
        if compositesPlaybackViewport {
            item.videoComposition = VideoPhotoExport.composition(clip: clip, appearance: movieAppearance,
                                                                  preview: true, previewQuality: previewQuality)
        } else if plateMasks?.hasDetections == true || [.half, .quarter, .eighth].contains(previewQuality) {
            item.videoComposition = VideoPhotoExport.composition(clip: clip,
                appearance: .init(plates: plateMasks, cover: plateCover), preview: true, previewQuality: previewQuality)
        } else {
            item.videoComposition = nil
        }
    }

    func deliverMovie(
        to destination: MovieDestination, original: Bool, container: VideoPhotoExport.Container = .mov,
        colorPolicy: VideoPhotoExport.ColorPolicy = .original, allCuts: Bool = false
    ) {
        guard let clip, !isBusy, original || hasTimelineSelection, !allCuts || (!cuts.isEmpty && !original) else { return }
        pause()
        if original, destination == .files {
            movieDelivery = MovieDelivery(source: clip.source)
            return
        }
        isSavingMovie = true
        let jobs: [(number: Int?, cut: CutSegment?)]
        if allCuts {
            jobs = recordedCuts.enumerated().map { ($0.offset + 1, $0.element) }
        } else {
            jobs = [(cuts.firstIndex { $0.id == activeCutID }.map { $0 + 1 }, nil)]
        }
        movieProgress = .initial
        status = allCuts ? "각 컷을 별도 영상으로 준비합니다." : "내보낼 영상을 준비하는 중입니다."
        let appearance = movieAppearance
        let trimmedRange = trim
        saveTask = Task {
            defer {
                isSavingMovie = false
                movieProgress = nil
                saveTask = nil
            }
            do {
                if destination == .photos { try await PhotoLibrarySave.authorize() }
                let delivery: MovieDelivery
                if original {
                    delivery = MovieDelivery(source: clip.source)
                } else {
                    delivery = try MovieDelivery(sourceName: clip.metadata.fileName, container: container,
                                                 cutNumbers: jobs.map { $0.number },
                                                 cutNames: jobs.map { allCuts ? $0.cut?.name : selectedCutName })
                    for (index, job) in jobs.enumerated() {
                        try Task.checkCancellation()
                        do {
                            let source: VideoClip
                            let look: VideoPhotoExport.Appearance
                            if let cut = job.cut, cut.id != activeCutID {
                                source = try await clipForExport(cut)
                                look = try await exportAppearance(for: cut, clip: source, base: appearance)
                            } else { source = clip; look = appearance }
                            try await VideoPhotoExport.render(clip: source, appearance: look, colorPolicy: colorPolicy,
                                                              container: container, trim: job.cut?.trim ?? trimmedRange,
                                                              to: delivery.urls[index]) {
                                self.movieProgress = $0.duringJob(index, of: jobs.count)
                            }
                        } catch {
                            try Task.checkCancellation()
                            if let number = job.number {
                                throw CutExportError(number: number, reason: error.localizedDescription)
                            }
                            throw error
                        }
                    }
                }
                try Task.checkCancellation()
                switch destination {
                case .photos:
                    movieProgress = .init(fraction: 0.99, stage: .saving)
                    try await PhotoLibrarySave.save(delivery.urls, type: .video)
                    movieProgress = .completed
                    status = "100% · 사진 앱에 영상 \(delivery.urls.count)개를 저장했습니다."
                case .files:
                    movieProgress = .completed
                    movieDelivery = delivery
                    status = "100% · 준비한 파일을 저장할 위치를 선택하세요."
                }
            } catch is CancellationError {
                status = "영상 저장을 취소했습니다."
            } catch {
                status = "영상 저장 중 오류가 발생했습니다."
                showError(error)
            }
        }
    }

    private var movieAppearance: VideoPhotoExport.Appearance {
        .init(plates: plateMasks, cover: plateCover, tracking: playbackSubject,
              lockStrength: effectiveLockStrength, zoom: previewZoom, speedStrength: effectiveSpeedStrength,
              speedMode: speedAnalysisMode, speedTracking: speedPreview, motionBlur: motionBlur,
              blurCamera: cameraMotion, edges: stabilizationEdges, framing: framing, cameraMotion: activeCameraMotion, cameraStrength: cameraStrength,
              cinematicPlan: activeCinematicPlan, cinematicZoomLimit: cinematicZoomLimit, resolution: exportResolution, cadence: exportCadence)
    }

    private func clipForExport(_ cut: CutSegment) async throws -> VideoClip {
        if cut.sourceID == currentSourceID, let clip { return clip }
        if let cached = sourceCache[TimelineSource.key(cut.sourceID)] { return cached }
        let url = try await timelineURL(cut.sourceID)
        return try await MediaImport.openProjectMedia(url)
    }

    func deliverTimeline(to destination: MovieDestination, container: VideoPhotoExport.Container = .mov,
                         colorPolicy: VideoPhotoExport.ColorPolicy = .original, streamCopy: Bool = false) {
        guard !isBusy, timelineEnabled, !cuts.isEmpty, !streamCopy || canStreamCopyTimeline, let clip else { return }
        pause()
        let sequence = editSequence
        let selected = activeCutID
        let base = movieAppearance
        let name = currentProject?.name ?? clip.metadata.fileName
        let total = streamCopy ? 1 : sequence.cuts.count + 1
        isSavingMovie = true
        movieProgress = .initial
        saveTask = Task {
            defer { isSavingMovie = false; movieProgress = nil; saveTask = nil }
            do {
                if destination == .photos { try await PhotoLibrarySave.authorize() }
                let delivery = try MovieDelivery(sourceName: name, container: container)
                let intermediates = streamCopy ? nil : try MovieDelivery(sourceName: name, container: .mov,
                                                                          cutNumbers: sequence.cuts.indices.map { Optional($0 + 1) })
                var pieces: [SequenceMovieExport.Segment] = []
                for (index, cut) in sequence.cuts.enumerated() {
                    try Task.checkCancellation()
                    do {
                        let source = try await clipForExport(cut)
                        let gap = cut.gapBefore?.time ?? .zero
                        if let intermediate = intermediates?.urls[index] {
                            let appearance = cut.id == selected ? base : try await exportAppearance(for: cut, clip: source, base: base)
                            try await VideoPhotoExport.render(clip: source, appearance: appearance, colorPolicy: colorPolicy,
                                                              trim: cut.trim, to: intermediate) {
                                self.movieProgress = $0.duringJob(index, of: total)
                            }
                            pieces.append(.init(url: intermediate, gap: gap))
                        } else {
                            let frames = Array(source.frames.timestamps[cut.trim.indices(in: source.frames)])
                            pieces.append(.init(url: source.asset.url, range: cut.trim.timeRange(in: source), frameTimes: frames, gap: gap))
                        }
                    } catch {
                        try Task.checkCancellation()
                        throw CutExportError(number: index + 1, reason: error.localizedDescription)
                    }
                }
                try await SequenceMovieExport.assemble(pieces, tailGap: sequence.tailGap?.time ?? .zero, container: container, to: delivery.urls[0]) {
                    self.movieProgress = $0.duringJob(total - 1, of: total)
                }
                try Task.checkCancellation()
                if destination == .photos {
                    movieProgress = .init(fraction: 0.99, stage: .saving)
                    try await PhotoLibrarySave.save(delivery.urls, type: .video)
                    movieProgress = .completed
                    status = "100% · 사진 앱에 전체 타임라인을 저장했습니다."
                } else {
                    movieProgress = .completed
                    movieDelivery = delivery
                    status = "100% · 준비한 전체 영상을 저장할 위치를 선택하세요."
                }
                withExtendedLifetime(intermediates) { }
            } catch is CancellationError { status = "내보내기를 취소했습니다." }
            catch { showError(error) }
        }
    }

    func deliverPNGFrames() {
        guard !isBusy, hasTimelineSelection, let clip else { return }
        pause()
        var appearance = movieAppearance
        appearance.cadence = .source
        let currentTrim = trim
        isSavingMovie = true
        movieProgress = .initial
        saveTask = Task {
            defer { isSavingMovie = false; movieProgress = nil; saveTask = nil }
            do {
                let delivery = try MovieDelivery(framesFor: clip.metadata.fileName)
                try await PNGFrameExport.render(clip: clip, appearance: appearance, trim: currentTrim,
                                                colorPolicy: .rec709, to: delivery.urls[0]) {
                    self.movieProgress = .init(fraction: 0.99 * Double($0.processed) / Double(max(1, $0.total)), stage: .rendering)
                }
                try Task.checkCancellation()
                movieProgress = .completed
                movieDelivery = delivery
                status = "100% · 준비한 프레임 폴더를 저장할 위치를 선택하세요."
            } catch is CancellationError { status = "PNG 저장을 취소했습니다." }
            catch { showError(error) }
        }
    }

    private struct CutExportError: LocalizedError {
        let number: Int
        let reason: String
        var errorDescription: String? { "컷 \(number) 저장 중 오류가 발생했습니다.\n\(reason)" }
    }

    private func exportAppearance(for cut: CutSegment, clip: VideoClip,
                                  base: VideoPhotoExport.Appearance) async throws -> VideoPhotoExport.Appearance {
        let cinematic = cut.cinematic.enabled ? cut.cinematic.edit : nil
        let look = cut.sourceID == currentSourceID ? currentLook : sourceLooks[TimelineSource.key(cut.sourceID)] ?? .init()
        let adjustments = cut.look ?? legacyCutLook
        var appearance = VideoPhotoExport.Appearance(plates: look.masks, cover: base.cover, zoom: adjustments.zoom,
                                                     speedMode: adjustments.speedMode, motionBlur: adjustments.blur, blurCamera: look.camera,
                                                     edges: adjustments.edges, framing: look.framing, cameraStrength: base.cameraStrength,
                                                     resolution: base.resolution, cadence: base.cadence)
        appearance.cinematicPlan = cinematic?.plan
        appearance.cinematicZoomLimit = cut.cinematic.zoomLimit
        appearance.cameraMotion = cinematic == nil && look.cameraEnabled ? look.camera : nil
        let tracked = cinematic == nil ? cut.tracking : cinematic?.subject
        if let tracked { appearance.tracking = try await TrackingPreview.prepare(result: tracked, geometry: clip.geometry) }
        else { appearance.tracking = nil }
        appearance.lockStrength = cinematic == nil && appearance.cameraMotion == nil && adjustments.lockEnabled ? adjustments.lockStrength : 0
        appearance.speedTracking = try await prepareSpeed(adjustments.speedEvidence, in: clip)
        let speedEnabled = cinematic == nil ? adjustments.speedEnabled : cut.cinematic.speedEnabled
        appearance.speedStrength = speedEnabled ? adjustments.speedStrength : 0
        return appearance
    }

    func finishMovieDelivery(saved: Bool) {
        guard let delivery = movieDelivery else { return }
        movieDelivery = nil
        status = saved ? (delivery.isFrameSequence ? "PNG 프레임을 저장했습니다." : "파일 앱에 영상 \(delivery.urls.count)개를 저장했습니다.")
            : "파일 저장을 취소했습니다."
    }

    func cancelMovieSave() {
        saveTask?.cancel()
    }

    func showError(_ error: Error) {
        errorMessage = error.localizedDescription
    }
}
