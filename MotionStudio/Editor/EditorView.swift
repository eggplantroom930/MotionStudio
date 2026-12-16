import AVFoundation
import Combine
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

enum EditorPalette {
    static let background = Color(red: 0.055, green: 0.057, blue: 0.074)
    static let surface = Color(red: 0.095, green: 0.102, blue: 0.129)
    static let line = Color.white.opacity(0.09)
    static let accent = Color(red: 0.66, green: 0.59, blue: 1)
}

@MainActor
struct EditorView: View {
    private enum InspectorTab: String, CaseIterable, Identifiable {
        case tracking = "추적", adjustment = "보정", cinematic = "시네마틱", privacy = "가림", info = "정보"
        var id: Self { self }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var model = EditorModel()
    @StateObject private var identity = StudioIdentity()
    @State private var importing = false
    @State private var importingTimelineMedia = false
    @State private var relinking = false
    @State private var relinkSourceID: UUID?
    @State private var cutWorkspace = true
    @State private var pickingPhotoVideo = false
    @State private var photoSelection: PhotosPickerItem?
    @State private var exporting = false
    @State private var document: TrackingDocument?
    @State private var editingAnalysisPreset = false
    @State private var fullscreen = false
    @State private var editingPhoto = false
    @State private var editingIdentity = false
    @State private var showingProjects = false
    @State private var showingEditor = false
    @State private var showInspector = true
    @State private var renamingCut = false
    @State private var cutName = ""
    @State private var inspectorTab: InspectorTab = .tracking
    @State private var confirmingRec709 = false
    @State private var rec709Target: MovieDestination = .photos
    @State private var rec709Container: VideoPhotoExport.Container = .mov
    @State private var rec709AllCuts = false
    @State private var rec709Timeline = false
    @State private var showingModels = false
    @State private var reviewingExport = false
    @State private var pendingExport: (() -> Void)?

    var body: some View {
        Group {
            if showingEditor {
                workspace
            } else {
                StudioHome(
                    identity: identity, hasOpenProject: model.clip != nil, isOpeningProject: model.isImporting, projects: model.projects,
                    openPhotos: { pickingPhotoVideo = true }, openFiles: { importing = true },
                    openPhotoEditor: { editingPhoto = true }, openProjects: { showingProjects = true }, openProject: openFromHome,
                    openSettings: { editingIdentity = true }, resumeEditing: { showingEditor = true }
                )
                .task { await model.reloadProjects() }
            }
        }
        .background(EditorPalette.background.ignoresSafeArea())
        .tint(EditorPalette.accent)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.20), value: showingEditor)
        .fullScreenCover(isPresented: $editingPhoto) {
            PhotoPlateEditor().preferredColorScheme(.dark)
        }
        .sheet(isPresented: $editingIdentity) { StudioIdentitySettings(identity: identity, models: model) }
        .sheet(isPresented: $showingModels) {
            PrivacyModelManager(clip: model.clip, frame: model.frameIndex, cameraModel: $model.trackingMode,
                                pointModel: $model.cinematicEngine, onChange: { model.privacyModelRevision += 1 })
        }
        .confirmationDialog("내보내기 전 가림 검토", isPresented: $reviewingExport, titleVisibility: .visible) {
            Button("타임라인에서 검토") {
                pendingExport = nil
                inspectorTab = .privacy
                showInspector = true
                if let frame = model.privacyReviewFrame { model.seek(to: frame) }
            }
            Button("검토 없이 내보내기", role: .destructive) {
                let export = pendingExport
                pendingExport = nil
                export?()
            }
            Button("취소", role: .cancel) { pendingExport = nil }
        } message: {
            Text("아직 검토하지 않은 가림 구간이 있습니다. 검출되지 않은 번호판이나 얼굴, 추적 실패 또는 약한 가림으로 원본 정보가 보일 수 있습니다.")
        }
        .sheet(isPresented: $showingProjects) { RecentProjectsView(model: model, onOpened: { showingEditor = true }) }
        .sheet(item: Binding(get: { model.movieDelivery }, set: { item in
            if item == nil { model.finishMovieDelivery(saved: false) }
        })) { delivery in
            MovieDeliveryPicker(delivery: delivery, completion: model.finishMovieDelivery)
        }
        .confirmationDialog("Rec.709 8비트 SDR로 저장", isPresented: $confirmingRec709, titleVisibility: .visible) {
            Button("Rec.709로 계속") {
                if rec709Timeline { model.deliverTimeline(to: rec709Target, container: rec709Container, colorPolicy: .rec709) }
                else { model.deliverMovie(to: rec709Target, original: false, container: rec709Container, colorPolicy: .rec709, allCuts: rec709AllCuts) }
            }
            Button("취소", role: .cancel) { }
        } message: {
            Text("편집본의 비트 심도, HDR 밝기 또는 색이 달라질 수 있습니다. 해상도와 프레임 수는 저장 전에 확인합니다.")
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.movie], allowsMultipleSelection: importingTimelineMedia) { result in
            let addingMedia = importingTimelineMedia
            let relinkingMedia = relinking
            let source = relinkSourceID
            importingTimelineMedia = false
            relinking = false
            switch result {
            case .success(let urls):
                if relinkingMedia, let url = urls.first {
                    Task { await model.relinkTimelineMedia(source, from: url) }
                } else if addingMedia {
                    Task { await model.addTimelineMedia(urls) }
                } else if let url = urls.first {
                    Task {
                        if await model.importVideo({ try await MediaImport.open(url) }) { showingEditor = true }
                    }
                }
            case .failure(let error):
                model.showError(error)
            }
        }
        .photosPicker(
            isPresented: $pickingPhotoVideo,
            selection: $photoSelection,
            matching: .videos,
            preferredItemEncoding: .current
        )
        .onChange(of: photoSelection) { _, item in
            guard let item else { return }
            photoSelection = nil
            Task {
                let opened = await model.importVideo {
                    guard let video = try await item.loadTransferable(type: PhotoLibraryVideo.self) else {
                        throw MediaError.photoVideoUnavailable
                    }
                    return try await MediaImport.open(video.source)
                }
                if opened { showingEditor = true }
            }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: document?.contentType ?? .json, defaultFilename: exportName) { result in
            document = nil
            if case .failure(let error) = result { model.showError(error) }
        }
        .alert("작업 오류", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("확인") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .alert("컷 이름", isPresented: $renamingCut) {
            TextField("컷 이름", text: $cutName)
            Button("저장") { model.renameSelectedCut(cutName) }
            Button("취소", role: .cancel) {}
        }
        .onChange(of: renamingCut) { _, active in model.isEnteringTimelineText = active }
        .onChange(of: inspectorTab) { _, tab in
            if tab != .cinematic { model.cancelCinematicSelection() }
        }
        .modifier(EditorPlaybackEvents(model: model))
    }

    private func openFromHome(_ project: RecentProject) {
        Task { if await model.openProject(project) { showingEditor = true } }
    }

    private var workspace: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 800 && geometry.size.width > geometry.size.height
            let showsPanel = !fullscreen && showInspector && model.clip != nil
            let showsMedia = !fullscreen && cutWorkspace && model.clip != nil
            VStack(spacing: 10) {
                header(compact: geometry.size.width < 590)
                if model.clip != nil && !fullscreen { quickActions }
                if wide {
                    HStack(spacing: 10) {
                        if showsMedia { mediaBin.frame(width: min(238, max(166, geometry.size.width * 0.20))) }
                        viewer
                        if showsPanel && !cutWorkspace { inspector.frame(width: 302) }
                    }
                } else {
                    viewer.frame(minHeight: 112)
                    if showsMedia { mediaBin.frame(height: min(136, geometry.size.height * 0.16)) }
                    else if showsPanel { inspector.frame(height: min(256, geometry.size.height * 0.35)) }
                }
                if model.clip != nil {
                    if cutWorkspace && !fullscreen { SequenceTimelineView(model: model) }
                    TimelineView(model: model, sequenceWorkspace: cutWorkspace)
                }
                HStack(alignment: .firstTextBaseline) {
                    Text(model.status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .layoutPriority(1)
                    Spacer(minLength: 12)
                    AppVersionView()
                }
                .padding(.horizontal, 4)
            }
            .padding(geometry.size.width < 650 ? 10 : 16)
        }
    }

    private var mediaBin: some View {
        TimelineMediaBin(model: model) {
            importingTimelineMedia = true
            importing = true
        } relink: { id in
            relinking = true
            relinkSourceID = id
            importing = true
        }
    }

    private func header(compact: Bool) -> some View {
        HStack(spacing: compact ? 6 : 10) {
            Button {
                model.pause()
                fullscreen = false
                showingEditor = false
                Task { await model.flushProject() }
            } label: {
                Label("홈으로", systemImage: "house").labelStyle(.iconOnly)
            }
            .disabled(model.isBusy)
            Button { editingIdentity = true } label: {
                HStack(spacing: 10) {
                    StudioBadge(icon: identity.icon, image: identity.customImage, size: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.currentProject?.name ?? identity.displayName).font(.headline).lineLimit(1)
                        if let name = model.clip?.metadata.fileName, !compact {
                            Text(name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)
            .accessibilityHint("이름 및 아이콘 설정")
            Spacer(minLength: 4)
            Menu {
                Button {
                    pickingPhotoVideo = true
                } label: {
                    Label("사진 앱에서 영상", systemImage: "film")
                }
                Button {
                    model.pause()
                    editingPhoto = true
                } label: {
                    Label("사진 번호판 가리기", systemImage: "photo.on.rectangle")
                }
                Button {
                    importing = true
                } label: {
                    Label("파일 앱", systemImage: "folder")
                }
                .keyboardShortcut("o", modifiers: .command)
                Button { showingProjects = true } label: {
                    Label("프로젝트 기록", systemImage: "clock.arrow.circlepath")
                }
                Button { editingIdentity = true } label: {
                    Label("앱 이름 및 아이콘", systemImage: "app.badge")
                }
            } label: {
                toolbarLabel("열기", icon: "folder", compact: compact)
            }
            .disabled(model.isBusy)
            if model.clip != nil && !fullscreen {
                Button { cutWorkspace = true; model.cancelCinematicSelection() } label: {
                    toolbarLabel("컷 편집", icon: "scissors", compact: compact)
                }
                .tint(cutWorkspace ? EditorPalette.accent : .secondary)
                Button { cutWorkspace = false; showInspector = true } label: {
                    toolbarLabel("카메라 트래킹", icon: "scope", compact: compact)
                }
                .tint(cutWorkspace ? .secondary : EditorPalette.accent)
            }
            if model.clip != nil && !fullscreen && !cutWorkspace {
                Button { showInspector.toggle() } label: {
                    Label(showInspector ? "설정 패널 숨기기" : "설정 패널 열기", systemImage: "sidebar.trailing")
                        .labelStyle(.iconOnly)
                }
            }
            fullscreenButton.disabled(model.clip == nil)
            exportMenu(compact: compact)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 9))
    }

    private var quickActions: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                Button("실행 취소", systemImage: "arrow.uturn.backward", action: model.undoTimelineEdit)
                    .labelStyle(.iconOnly).keyboardShortcut("z").disabled(!model.canUndoTimeline)
                Button("다시 실행", systemImage: "arrow.uturn.forward", action: model.redoTimelineEdit)
                    .labelStyle(.iconOnly).keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedoTimeline)
                Button(model.transportPlaying ? "일시 정지" : "재생",
                       systemImage: model.transportPlaying ? "pause.fill" : "play.fill") {
                    model.toggleTransport(sequence: cutWorkspace)
                }.labelStyle(.iconOnly).disabled(!model.canToggleTransport)
                Button("분할", systemImage: "scissors", action: model.splitAtPlayhead)
                    .disabled(!model.canSplitAtPlayhead)
                Menu("선택 컷", systemImage: "film") {
                    Button("이름 바꾸기", systemImage: "pencil") {
                        cutName = model.selectedCutName ?? ""
                        renamingCut = true
                    }
                    Button("이 컷을 사진 앱에 저장", systemImage: "photo") { exportEdited(to: .photos, container: .mov) }
                    Button("이 컷을 파일로 저장", systemImage: "folder") { exportEdited(to: .files, container: .mov) }
                    Button("이 컷 삭제", systemImage: "trash", role: .destructive) { model.deleteTimelineCut(ripple: false) }
                    Button("이 컷 리플 삭제", systemImage: "arrow.left.to.line", role: .destructive) { model.deleteTimelineCut(ripple: true) }
                }.disabled(model.isBusy || !model.hasTimelineSelection)
                Button("보정", systemImage: "slider.horizontal.3") {
                    model.cancelCinematicSelection()
                    cutWorkspace = false
                    inspectorTab = .adjustment
                    showInspector = true
                }
                Button("모델", systemImage: "cpu") { showingModels = true }
                    .disabled(model.isBusy)
            }
            .font(.callout)
            .buttonStyle(.bordered)
            .disabled(model.isEnteringTimelineText)
        }.scrollIndicators(.hidden)
    }

    @ViewBuilder
    private func toolbarLabel(_ title: String, icon: String, compact: Bool) -> some View {
        if compact { Label(title, systemImage: icon).labelStyle(.iconOnly) }
        else { Label(title, systemImage: icon) }
    }

    private var fullscreenButton: some View {
        Button {
            fullscreen.toggle()
        } label: {
            Label(fullscreen ? "전체화면 닫기" : "전체화면",
                  systemImage: fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .labelStyle(.iconOnly)
        }
        .buttonStyle(.bordered)
    }

    private func exportMenu(compact: Bool) -> some View {
        Menu {
            Button {
                if model.hasMovieEdits || model.privacyReviewFrame != nil { exportEdited(to: .photos, container: .mov) }
                else { model.deliverMovie(to: .photos, original: true) }
            } label: {
                Label(model.cuts.isEmpty ? "동영상을 사진 앱에 저장" : "이 컷을 사진 앱에 저장", systemImage: "photo.badge.arrow.down")
            }
            Menu(model.cuts.isEmpty ? "편집본을 파일로 저장" : "이 컷을 파일로 저장") {
                ForEach(VideoPhotoExport.Container.allCases) { container in
                    Button(container.rawValue.uppercased()) { exportEdited(to: .files, container: container) }
                }
                Button("PNG 무손실 프레임 · Rec.709") { withPrivacyReview { model.deliverPNGFrames() } }
            }
            if !model.cuts.isEmpty {
                Menu("전체 타임라인 저장") {
                    Button("사진 앱 · 고품질 MOV") { exportTimeline(to: .photos, container: .mov) }
                    Button("파일 앱 · 고품질 MOV") { exportTimeline(to: .files, container: .mov) }
                    Button("파일 앱 · 고품질 MP4") { exportTimeline(to: .files, container: .mp4) }
                    Button("파일 앱 · 원본 스트림 복사") { model.deliverTimeline(to: .files, streamCopy: true) }
                        .disabled(!model.canStreamCopyTimeline)
                    Button("파일 앱 · Rec.709 호환 MOV") { withPrivacyReview(allSources: true) { confirmRec709(to: .files, container: .mov, timeline: true) } }
                }
                Menu("모든 컷을 개별 영상으로 저장") {
                    Button("사진 앱 · MOV") { exportEdited(to: .photos, container: .mov, allCuts: true) }
                    ForEach(VideoPhotoExport.Container.allCases) { container in
                        Button("파일 앱 · \(container.rawValue.uppercased())") {
                            exportEdited(to: .files, container: container, allCuts: true)
                        }
                    }
                }
            }
            Button { model.deliverMovie(to: .files, original: true) } label: {
                Label("원본 파일 그대로 복사", systemImage: "document.on.document")
            }
            if model.clip != nil {
                Picker("출력 해상도", selection: $model.exportResolution) {
                    ForEach(VideoPhotoExport.Resolution.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("출력 프레임레이트", selection: $model.exportCadence) {
                    ForEach(VideoPhotoExport.Cadence.allCases) { Text($0.label).tag($0) }
                }
                Menu("Rec.709 호환 저장") {
                    Button("사진 앱 · MOV") { withPrivacyReview { confirmRec709(to: .photos, container: .mov) } }
                    Button("파일 앱 · MOV") { withPrivacyReview { confirmRec709(to: .files, container: .mov) } }
                    Button("파일 앱 · MP4") { withPrivacyReview { confirmRec709(to: .files, container: .mp4) } }
                }
            }
            Divider()
            Button { export(.json) } label: {
                Label("추적 JSON 내보내기", systemImage: "doc.text")
            }
            .disabled(model.result == nil)
            Button { export(.csv) } label: {
                Label("추적 CSV 내보내기", systemImage: "tablecells")
            }
            .disabled(model.result == nil)
        } label: {
            toolbarLabel("내보내기", icon: "square.and.arrow.up", compact: compact)
        }
        .buttonStyle(.borderedProminent)
        .disabled(model.isBusy || model.clip == nil)
    }

    private func exportEdited(to destination: MovieDestination, container: VideoPhotoExport.Container, allCuts: Bool = false) {
        withPrivacyReview(allSources: allCuts) {
            if model.needsRec709ForMovie { confirmRec709(to: destination, container: container, allCuts: allCuts) }
            else { model.deliverMovie(to: destination, original: false, container: container, allCuts: allCuts) }
        }
    }

    private func exportTimeline(to destination: MovieDestination, container: VideoPhotoExport.Container) {
        withPrivacyReview(allSources: true) {
            if model.needsRec709ForMovie { confirmRec709(to: destination, container: container, timeline: true) }
            else { model.deliverTimeline(to: destination, container: container) }
        }
    }

    private func withPrivacyReview(allSources: Bool = false, _ export: @escaping () -> Void) {
        guard model.hasUnreviewedPrivacy(allSources: allSources) else { export(); return }
        pendingExport = export
        reviewingExport = true
    }

    private func confirmRec709(to destination: MovieDestination, container: VideoPhotoExport.Container, allCuts: Bool = false, timeline: Bool = false) {
        rec709Target = destination
        rec709Container = container
        rec709AllCuts = allCuts
        rec709Timeline = timeline
        confirmingRec709 = true
    }

    private var viewer: some View {
        Viewer(
            model: model, cinematicTools: inspectorTab == .cinematic, privacyTools: inspectorTab == .privacy,
            openPhotos: { pickingPhotoVideo = true },
            openFiles: { importing = true }
        )
        .overlay(alignment: .top) {
            if let progress = model.plateProgress {
                HStack {
                    ProgressView(value: Double(progress.processed), total: Double(progress.total)) {
                        Text("가림 분석 중")
                    }
                    Button(model.isPrivacyPaused ? "재개" : "일시정지", action: model.togglePrivacyPause)
                    Button("취소", role: .cancel, action: model.cancelPlateScan)
                }
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .padding(12)
            } else if model.isSavingMovie {
                HStack {
                    if let progress = model.movieProgress {
                        ProgressView(value: progress.fraction) {
                            Text(progress.stage.rawValue)
                        } currentValueLabel: {
                            Text("\(progress.percentage)%").monospacedDigit()
                        }
                    } else {
                        ProgressView("내보내는 중")
                    }
                    Button("취소", role: .cancel, action: model.cancelMovieSave)
                }
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .padding(12)
            } else if let progress = model.speedProgress ?? model.cinematicProgress ?? model.progress ?? model.cameraProgress {
                HStack {
                    ProgressView(value: Double(progress.processed), total: Double(progress.total)) {
                        let analyzer = model.cinematicStage == .subject ? model.cinematicAnalyzingEngine?.title : nil
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(model.speedProgress != nil ? model.speedEngine.title : analyzer ?? model.cinematicStage?.rawValue ?? (model.cameraProgress == nil ? "추적" : "영상 분석")) · \(progress.processed) / \(progress.total) 프레임")
                            if let detail = progress.detail { Text(detail).font(.caption2).foregroundStyle(.secondary) }
                        }
                    }
                    Button("취소", role: .cancel) {
                        if model.speedProgress != nil { model.cancelSpeedAnalysis() }
                        else if model.cinematicProgress != nil { model.cancelCinematic() }
                        else if model.cameraProgress != nil { model.cancelCameraAnalysis() }
                        else { model.cancelTracking() }
                    }
                }
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .padding(12)
            } else if model.isOpeningCut {
                ProgressView("컷 추적 결과를 여는 중")
                    .padding(12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    .padding(12)
            }
        }
    }

    private var inspector: some View {
        VStack(spacing: 0) {
            Picker("편집 설정", selection: $inspectorTab) {
                ForEach(InspectorTab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(12)
            Divider()
            ScrollView {
                Group {
                    switch inspectorTab {
                    case .tracking: trackingControls
                    case .adjustment: adjustmentControls
                    case .cinematic: cinematicControls
                    case .privacy: PrivacyInspector(model: model, openModels: { showingModels = true })
                    case .info: inspectorPanel
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }
        }
        .background(EditorPalette.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(EditorPalette.line).allowsHitTesting(false) }
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private var trackingControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("영역 모양", selection: Binding(get: { model.selectionShape }, set: model.setSelectionShape)) {
                ForEach(SubjectShape.allCases) { Text($0.title).tag($0) }
            }
            .disabled(model.isBusy || model.isPlaying)
            Picker("추적 엔진", selection: $model.trackingMode) {
                ForEach(model.selectionTrackingModes) { mode in Text(mode.loadTitle).tag(mode) }
            }
            .disabled(model.isBusy)
            Toggle("놓친 피사체 자동으로 다시 찾기", isOn: $model.autoRecoverSubject)
                .disabled(model.isBusy)
            Button(model.isSuggestingSubject ? "추천 영역을 찾는 중" : "AI 피사체 추천", systemImage: "sparkles") {
                Task { await model.suggestSubject() }
            }
            .buttonStyle(.bordered)
            .disabled(!model.canSelect)

            Button {
                model.beginTracking()
            } label: {
                Label(model.correctingFrame == nil ? "정방향 추적" : "수정 적용",
                      systemImage: "point.forward.to.point.capsulepath")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!model.canSelect || model.selection == nil)

            if model.selection != nil { selectionControls }
            if model.selection == nil, model.result != nil {
                if model.canExtendSubjectTracking {
                    Button("같은 피사체 찾아 추적 연장", systemImage: "arrow.clockwise", action: model.extendSubjectTracking)
                        .buttonStyle(.bordered)
                }
                Button("영역 다시 조정", action: model.editTrackedRegion)
                    .buttonStyle(.bordered)
                    .disabled(!model.canSelect)
            }
            if model.canCorrectTracking, model.correctingFrame == nil {
                Button("이 프레임부터 수정", action: model.startCorrection)
                    .buttonStyle(.bordered)
                    .disabled(!model.canSelect)
            }
            if model.selection != nil || model.result != nil {
                Button("피사체 초기화", role: .destructive, action: model.resetSubject)
                    .buttonStyle(.bordered)
                    .disabled(model.isBusy)
            }

        }
    }

    private var adjustmentControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            cameraControls
            Divider()
            if model.result?.hasTrackedFrames == true {
                Toggle("피사체 고정", isOn: $model.isSubjectLockEnabled)
                    .disabled(model.isBusy || model.activeCameraMotion != nil)
                percentageSlider("고정 강도", value: $model.subjectLockStrength, range: 0...1)
                    .disabled(!model.isSubjectLockEnabled || model.isBusy || model.activeCameraMotion != nil)

                framingControls

                Divider()
            }
            speedControls
            Divider()
            if model.activeCinematicPlan == nil {
                Picker("화면 가장자리", selection: $model.stabilizationEdges) {
                ForEach(StabilizationEdges.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(model.isBusy)
            percentageSlider("안정화 줌", value: $model.previewZoom, range: StabilizationViewport.zoomRange)
                .disabled(model.isBusy)
            if model.result?.hasTrackedFrames == true || model.cameraMotion != nil {
                Toggle("줌 여유 활용", isOn: $model.framing.usesCropRoom)
                    .disabled(model.isBusy)
                if model.framing.usesCropRoom {
                    percentageSlider("줌 여유 활용 강도", value: $model.framing.cropRoomStrength, range: 0...1)
                        .disabled(model.isBusy || model.previewZoom <= 1 || (model.activeCameraMotion == nil && !model.isSubjectLockEnabled))
                    if model.previewZoom <= 1 {
                        Text("안정화 줌을 100%보다 높이면 네 방향의 여유를 사용할 수 있습니다.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            } else {
                percentageSlider("시네마틱 최대 확대", value: $model.cinematicZoomLimit, range: CinematicPlan.zoomLimits)
                    .disabled(model.isBusy)
            }
            Divider()
            Picker("모션 블러 품질", selection: $model.motionBlur.quality) {
                ForEach(MotionBlurSettings.Quality.allCases) { Text($0.title).tag($0) }
            }.disabled(model.isBusy)
            percentageSlider("모션 블러 강도", value: $model.motionBlur.strength, range: 0...1)
                .disabled(model.isBusy)
            if model.motionBlur.enabled && model.playbackSubject == nil && model.cameraMotion == nil {
                Text("피사체 추적 또는 영상 안정화에서 움직임을 분석하세요.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var speedControls: some View {
        VStack(alignment: .leading, spacing: 9) {
            Toggle("움직임 속도 보정", isOn: Binding(get: { model.speedPreviewEnabled }, set: { desired in
                if desired != model.speedPreviewEnabled { model.toggleSpeedPreview() }
            }))
            Picker("속도 곡선", selection: $model.speedAnalysisMode) {
                ForEach(SpeedAnalysisMode.available) { Text($0.title).tag($0) }
            }
            percentageSlider("속도 보정 강도", value: $model.approachBalanceStrength, range: 0...1)
            Picker("피사체 측정 모델", selection: $model.speedEngine) {
                ForEach(model.activeSpeedEngines) { Text($0.loadTitle).tag($0) }
            }
            Button("선택 모델로 속도 다시 측정", systemImage: "waveform.path", action: model.analyzeSpeed)
            if let used = model.speedEngineUsed {
                detail("사용 중인 측정 모델", used.title)
                Button("측정 결과 초기화", action: model.clearSpeedAnalysis)
            }
            if model.canBalanceSpeed {
                detail("미리보기 속도", "\(model.currentPreviewSpeed.formatted(.number.precision(.fractionLength(2))))×")
            } else {
                Text("추적한 피사체의 크기 변화가 충분할 때 속도가 바뀝니다.").font(.caption).foregroundStyle(.secondary)
            }
        }.disabled(model.isBusy || !model.hasTimelineSelection)
    }

    private var cinematicControls: some View {
        VStack(alignment: .leading, spacing: 13) {
            if let draft = model.cinematicSelectionDraft {
                cinematicSelectionControls(draft: draft)
            } else {
                cinematicTargetControls
                cinematicOutputControls
            }
        }
    }

    private func cinematicSelectionControls(draft: EditorModel.CinematicSelectionDraft) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("시네마틱 피사체 선택").font(.headline)
            Text(model.canPickCinematicTarget ? "미리보기에서 영역을 그린 뒤 손잡이로 맞추세요." : "남길 구간에서 끝점보다 앞선 프레임으로 이동하세요.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("영역 모양", selection: Binding(get: { model.cinematicSelectionDraft?.shape ?? draft.shape },
                                               set: model.changeCinematicSelectionShape)) {
                ForEach(SubjectShape.allCases) { Text($0.title).tag($0) }
            }
            Button("이 피사체로 분석", systemImage: "scope", action: model.finishCinematicSelection)
                .buttonStyle(.borderedProminent)
                .disabled(draft.region == nil || !model.canSelect || !model.canPickCinematicTarget)
            Button("선택 취소", role: .cancel, action: model.cancelCinematicSelection)
        }
    }

    private var cinematicTargetControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("피사체").font(.headline)
            if let target = model.cinematicTarget {
                Button { model.seek(to: target.frameIndex) } label: {
                    Label("\(target.frameIndex + 1)번 프레임 · \(target.selection.shape.title)", systemImage: "scope")
                }
                .disabled(model.isBusy)
                Button("직접 지정 해제", action: model.clearCinematicTarget)
                    .font(.caption).disabled(model.isBusy)
                if !model.canAnalyzeCinematicTarget {
                    Text("남길 구간에서 끝점보다 앞선 프레임으로 피사체를 다시 지정하세요.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if model.cinematic?.manualTarget != target, model.cinematicProgress == nil {
                    Text("지정한 피사체로 분석이 필요합니다.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("자동 선택").font(.caption).foregroundStyle(.secondary)
            }
            Button(model.cinematicTarget == nil ? "현재 프레임에서 피사체 선택" : "현재 프레임에서 다시 지정",
                   systemImage: "selection.pin.in.out", action: model.beginCinematicSelection)
                .buttonStyle(.bordered)
                .disabled(!model.canPickCinematicTarget)
        }
    }

    private var cinematicOutputControls: some View {
        VStack(alignment: .leading, spacing: 13) {
            Picker("분석 품질", selection: $model.analysisQuality) {
                ForEach(AnalysisQuality.allCases) { Text($0.title).tag($0) }
            }
            .disabled(model.isBusy)
            if model.analysisQuality == .custom {
                Picker("추적 모델", selection: $model.cinematicEngine) {
                    ForEach(CinematicTracker.available.filter {
                        !model.analysisStages.contains($0) && ($0 != .highest || model.analysisStages.isEmpty)
                    }) { Text($0.loadTitle).tag($0) }
                }
                .disabled(model.isBusy)
            } else {
                ForEach(model.analysisQuality.engines) { engine in
                    Label(engine.title, systemImage: "cpu").font(.caption)
                }
            }
            DisclosureGroup("고급 분석 설정") {
                if model.analysisQuality == .custom { analysisStages }
                if model.cinematicPipeline.engines.count > 1 {
                    Picker("결과 결합", selection: $model.trackingFusion) {
                        ForEach(TrackingFusion.allCases) { Text($0.title).tag($0) }
                    }
                }
                Toggle("추론 시간 제한 해제", isOn: $model.unlimitedAnalysis)
                Toggle("완료한 모델 분석 저장 및 재사용", isOn: $model.reuseAnalysisPasses)
                    .disabled(model.currentProject == nil)
                Button("분석 프리셋 관리", systemImage: "square.and.arrow.up.on.square") {
                    editingAnalysisPreset = true
                }
                Text("포인트 모델은 고정 입력 크기로 동작합니다. 분석용 픽셀과 최종 출력 해상도는 별도로 관리합니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .disabled(model.isBusy)
            .sheet(isPresented: $editingAnalysisPreset) { AnalysisPresetView(model: model) }
            if !model.cinematicPipeline.missing.isEmpty {
                Text("설치 필요 · " + model.cinematicPipeline.missing.map(\.title).joined(separator: ", "))
                    .font(.caption).foregroundStyle(.orange)
            }
            Toggle("놓친 피사체 자동으로 다시 찾기", isOn: $model.autoRecoverSubject)
                .disabled(model.isBusy)
            Button(model.cinematic == nil ? "시네마틱 분석" : "다시 분석", systemImage: "sparkles.tv", action: model.analyzeCinematic)
                .buttonStyle(.borderedProminent)
                .disabled(model.isBusy || model.clip == nil || !model.canAnalyzeCinematicTarget || !model.cinematicPipeline.missing.isEmpty)
            if let edit = model.cinematic {
                if let report = edit.analysisReport {
                    DisclosureGroup("모델 비교 · \(report.method.title)") {
                        ForEach(report.measurements) { measurement in
                            let suffix = measurement.reused == true ? " · 복원" : ""
                            detail(measurement.engine.title, "\(measurement.tracked) 프레임 · \(measurement.seconds.formatted(.number.precision(.fractionLength(1))))초" + suffix)
                        }
                        detail("결과 불일치", "\(report.disputedFrames.count) 프레임")
                        AnalysisComparisonChart(report: report) { model.seek(to: $0) }
                        if let first = report.disputedFrames.first(where: { $0 > model.frameIndex }) ?? report.disputedFrames.first {
                            Button("불일치 프레임으로 이동", systemImage: "exclamationmark.triangle") { model.seek(to: first) }
                        }
                    }
                } else if let used = edit.trackerUsed {
                    detail("적용된 모델", used.title)
                }
                Toggle("시네마틱 적용", isOn: $model.isCinematicEnabled)
                    .disabled(model.isBusy)
                percentageSlider("최대 확대", value: $model.cinematicZoomLimit, range: CinematicPlan.zoomLimits)
                    .disabled(model.isBusy || !model.isCinematicEnabled)
                if let time = model.currentTime, model.isCinematicEnabled {
                    let actual = edit.plan.transform(at: time, zoomLimit: model.cinematicZoomLimit).zoom
                    detail("현재 확대", Double(actual).formatted(.percent.precision(.fractionLength(0))))
                }
                speedControls
            } else {
                Text("선택한 피사체와 배경 움직임을 분석합니다. 화면은 실제 영상으로 채웁니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var analysisStages: some View {
        VStack(alignment: .leading) {
            ForEach(Array(model.analysisStages.enumerated()), id: \.element) { index, engine in
                HStack {
                    Text(engine.title).font(.caption)
                    Spacer()
                    Button("앞으로", systemImage: "arrow.up") {
                        if index == 0 {
                            let previous = model.cinematicEngine
                            model.cinematicEngine = engine
                            model.analysisStages[0] = previous
                        } else {
                            model.analysisStages.swapAt(index, index - 1)
                        }
                    }
                    Button("제거", systemImage: "minus.circle") { model.analysisStages.removeAll { $0 == engine } }
                }
                .labelStyle(.iconOnly)
            }
            let choices = CinematicTracker.available.filter {
                $0 != .highest && $0 != model.cinematicEngine && !model.analysisStages.contains($0)
            }
            Menu("추적 모델 추가", systemImage: "plus") {
                ForEach(choices) { engine in
                    Button(engine.loadTitle) {
                        if model.cinematicEngine == .highest { model.cinematicEngine = engine == .openCV ? .openCVFast : .openCV }
                        model.analysisStages.append(engine)
                    }
                }
            }
            .disabled(choices.isEmpty)
        }
    }

    private var cameraControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("안정화 분석", selection: $model.prefersBackgroundStabilization) {
                Text("가벼움 · OpenCV 이동").tag(false)
                Text("고품질 · OpenCV 배경 특징점").tag(true)
            }
            if model.cameraMotion != nil {
                Toggle("일반 영상 안정화", isOn: $model.isCameraStabilizationEnabled)
                percentageSlider("안정화 강도", value: $model.cameraStrength, range: 0...1)
                    .disabled(!model.isCameraStabilizationEnabled)
            }
            Button(model.cameraMotion == nil ? "일반 영상 안정화 분석" : "배경 움직임 다시 분석",
                   systemImage: "waveform.path", action: model.analyzeCameraMotion)
                .buttonStyle(.bordered)
        }
        .disabled(model.isBusy)
    }

    private var framingControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("화면 기준 위치", selection: $model.framing.placement) {
                ForEach(StabilizationFraming.Placement.allCases) { Text($0.title).tag($0) }
            }
            HStack {
                Button(model.pointPicker == .subject ? "기준점 선택 취소" : "피사체 기준점 찍기", systemImage: "scope") {
                    model.beginPointPick(.subject)
                }
                Spacer()
                if model.framing.subject != CGPoint(x: 0.5, y: 0.5) {
                    Button("중앙") { model.framing.subject = CGPoint(x: 0.5, y: 0.5) }
                }
            }
            if model.framing.placement != .original {
                Button(model.framing.placement == .fixed ? "화면 목표점 찍기" : "A 위치 찍기", systemImage: "plus.circle") {
                    model.beginPointPick(.start)
                }
            }
            if model.framing.placement == .move {
                Button("B 위치 찍기", systemImage: "plus.circle") { model.beginPointPick(.end) }
                let a = model.framing.startTime?.time ?? model.trackingPreview?.firstTime
                let b = model.framing.endTime?.time ?? model.trackingPreview?.lastTime
                if let a, let b {
                    detail("이동 구간", "\(a.seconds.formatted(.number.precision(.fractionLength(2))))–\(b.seconds.formatted(.number.precision(.fractionLength(2))))초")
                }
                HStack {
                    Button("현재 프레임을 A로") { model.setFramingTime(start: true) }
                    Button("현재 프레임을 B로") { model.setFramingTime(start: false) }
                }
                if model.framing.startTime != nil || model.framing.endTime != nil {
                    Button("전체 추적 구간 사용") {
                        model.framing.startTime = nil
                        model.framing.endTime = nil
                    }
                }
            }
        }
        .font(.subheadline)
        .disabled(!model.isSubjectLockEnabled || model.isBusy || model.activeCameraMotion != nil)
    }


    private func percentageSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        let percentage = value.wrappedValue.formatted(.percent.precision(.fractionLength(0)))
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer(minLength: 6)
                Text(percentage).monospacedDigit()
            }
            .font(.subheadline)
            Slider(value: value, in: range, step: 0.01)
                .accessibilityLabel(title)
                .accessibilityValue(percentage)
        }
    }

    private var selectionControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let selection = model.selection {
                Label("피사체 영역", systemImage: "viewfinder.rectangular")
                    .font(.headline)
                ForEach(SelectionComponent.allCases) { component in
                    let value = Binding(
                        get: { Double(component.value(in: model.selection ?? selection)) },
                        set: { model.adjustSelection(component, value: $0) }
                    )
                    Stepper(value: value, in: 0...1, step: 0.0025) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(component.title)
                            Text(value.wrappedValue.formatted(.percent.precision(.fractionLength(2))))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        .font(.caption)
                    }
                    .disabled(!model.canSelect)
                }
            }
        }
    }

    private var inspectorPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("영상 정보", systemImage: "info.circle").font(.headline)
            if let clip = model.clip {
                let metadata = clip.metadata
                Text(metadata.fileName).font(.subheadline.weight(.medium)).lineLimit(2)
                Divider()
                detail("원본 크기", "\(metadata.width) × \(metadata.height)")
                detail("표시 크기", "\(metadata.displayWidth) × \(metadata.displayHeight)")
                detail("총 프레임", "\(clip.frames.timestamps.count)")
                detail("길이", "\(metadata.durationSeconds.formatted(.number.precision(.fractionLength(2))))초")
                detail("명목 FPS", metadata.nominalFrameRate?.formatted(.number.precision(.fractionLength(2))) ?? "미표기")
                detail("코덱", metadata.codec)
                detail("비트 심도", metadata.bitsPerComponent.map { "\($0)-bit" } ?? "미표기")
                detail("색 원색", metadata.colorPrimaries ?? "미표기")
                detail("전달 함수", VideoFormat.isXVYCCTransfer(metadata.transferFunction)
                    ? "xvYCC · IEC 61966-2-4" : (metadata.transferFunction ?? "미표기"))
                detail("색 행렬", metadata.yCbCrMatrix ?? "미표기")
                detail("오디오", metadata.hasAudio ? "있음" : "없음")

                if let sample = model.currentSample {
                    Divider()
                    switch sample.state {
                    case .seed:
                        detail("추적", "시작 프레임")
                    case .tracked:
                        detail("신뢰도", sample.confidence?.formatted(.percent.precision(.fractionLength(0))) ?? "미표기")
                        if let motion = sample.motion {
                            detail("재투영 오차", "\(motion.reprojectionErrorPixels.formatted(.number.precision(.fractionLength(2)))) px")
                            detail("유효 특징점", "\(motion.inlierCount) / \(motion.candidateCount)")
                            detail("원본 회전", "\(motion.rotationDegrees.formatted(.number.precision(.fractionLength(1))))°")
                            detail("크기 변화", motion.scale.formatted(.percent.precision(.fractionLength(0))))
                            if motion.reacquired { detail("추적", "템플릿 재탐색") }
                        }
                    case .lost:
                        detail("추적", "피사체 놓침")
                    }
                }
            } else {
                Text("영상을 열면 해상도, 코덱, 프레임 정보를 확인할 수 있습니다.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func detail(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 6)
            Text(value).multilineTextAlignment(.trailing).monospacedDigit()
        }
        .font(.caption)
        .accessibilityElement(children: .combine)
    }

    private var exportName: String {
        let name = model.clip?.metadata.fileName ?? "MotionStudio"
        return (name as NSString).deletingPathExtension + "-tracking"
    }

    private func export(_ format: TrackingDocument.Format) {
        guard let result = model.result else { return }
        do {
            document = try TrackingDocument(result, format: format)
            exporting = true
        } catch {
            model.showError(error)
        }
    }
}
