import AVFoundation
import Combine
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

enum EditorPalette {
    static let background = Color(red: 0.045, green: 0.060, blue: 0.076)
    static let surface = Color(red: 0.083, green: 0.106, blue: 0.133)
    static let accent = Color(red: 0.36, green: 0.89, blue: 0.73)
}

@MainActor
struct EditorView: View {
    @StateObject private var model = EditorModel()
    @State private var importing = false
    @State private var pickingPhotoVideo = false
    @State private var photoSelection: PhotosPickerItem?
    @State private var exporting = false
    @State private var document: TrackingDocument?
    @State private var fullscreen = false
    @State private var editingPhoto = false

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 940 && geometry.size.width > geometry.size.height
            VStack(spacing: 12) {
                if fullscreen {
                    HStack {
                        fullscreenButton
                        Spacer()
                        exportMenu
                    }
                    viewer
                } else if wide {
                    header
                    HStack(spacing: 12) {
                        ScrollView { toolsPanel }
                            .frame(width: 218)
                            .background(EditorPalette.surface, in: RoundedRectangle(cornerRadius: 8))
                        viewer
                        ScrollView { inspectorPanel }
                            .frame(width: 232)
                            .background(EditorPalette.surface, in: RoundedRectangle(cornerRadius: 8))
                    }
                } else {
                    header
                    viewer
                        .frame(minHeight: 150)
                    ScrollView {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .top, spacing: 12) {
                                toolsPanel.frame(minWidth: 218)
                                inspectorPanel.frame(minWidth: 232)
                            }
                            VStack(spacing: 12) {
                                toolsPanel
                                inspectorPanel
                            }
                        }
                    }
                    .frame(height: min(250, geometry.size.height * 0.29))
                }
                TimelineView(model: model)
                AppVersionView()
            }
            .padding(12)
        }
        .background(EditorPalette.background.ignoresSafeArea())
        .tint(EditorPalette.accent)
        .fullScreenCover(isPresented: $editingPhoto) {
            PhotoPlateEditor().preferredColorScheme(.dark)
        }
        .onChange(of: model.plateCover) { model.refreshPlateCover() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.movie], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    Task { await model.importVideo { try await MediaImport.open(url) } }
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
                await model.importVideo {
                    guard let video = try await item.loadTransferable(type: PhotoLibraryVideo.self) else {
                        throw MediaError.photoVideoUnavailable
                    }
                    return try await MediaImport.open(video.source)
                }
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
        .onReceive(Timer.publish(every: 0.12, on: .main, in: .common).autoconnect()) { _ in
            model.syncPlaybackTime()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) {
            model.playbackEnded($0)
        }
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification)) { event in
            guard let item = event.object as? AVPlayerItem, item === model.player.currentItem else { return }
            model.pause()
            model.showError(event.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error ?? MediaError.unreadable)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Label("MotionStudio", systemImage: "viewfinder")
                .font(.system(.title3, design: .monospaced).weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Spacer(minLength: 0)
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
            } label: {
                Label("열기", systemImage: "folder")
            }
            .disabled(model.isBusy)
            fullscreenButton.disabled(model.clip == nil)
            exportMenu
        }
        .buttonStyle(.bordered)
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

    private var exportMenu: some View {
        Menu {
            Button(action: model.saveMovieToPhotos) {
                Label("동영상을 사진 앱에 저장", systemImage: "photo.badge.arrow.down")
            }
            .disabled(model.clip == nil)
            Button { export(.json) } label: {
                Label("추적 JSON 내보내기", systemImage: "doc.text")
            }
            .disabled(model.result == nil)
            Button { export(.csv) } label: {
                Label("추적 CSV 내보내기", systemImage: "tablecells")
            }
            .disabled(model.result == nil)
        } label: {
            Label("내보내기", systemImage: "square.and.arrow.up")
        }
        .buttonStyle(.bordered)
        .disabled(model.isBusy || model.clip == nil)
    }

    private var viewer: some View {
        Viewer(
            model: model,
            openPhotos: { pickingPhotoVideo = true },
            openFiles: { importing = true }
        )
        .overlay(alignment: .top) {
            if let progress = model.plateProgress {
                HStack {
                    ProgressView(value: Double(progress.processed), total: Double(progress.total)) {
                        Text("번호판 찾는 중")
                    }
                    Button("취소", role: .cancel, action: model.cancelPlateScan)
                }
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .padding(12)
            } else if model.isSavingMovie {
                HStack {
                    ProgressView("사진 앱에 저장하는 중")
                    Button("취소", role: .cancel, action: model.cancelMovieSave)
                }
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                .padding(12)
            }
        }
    }

    private var toolsPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("트래킹", systemImage: "scope")
                .font(.headline)
            Text(model.status)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if model.clip != nil {
                Picker("추적 엔진", selection: $model.trackingMode) {
                    ForEach(TrackingMode.available) { mode in Text(mode.title).tag(mode) }
                }
                .disabled(model.isBusy)
            }

            Button {
                model.beginTracking()
            } label: {
                Label(model.correctingFrame == nil ? "정방향 추적" : "수정 적용",
                      systemImage: "point.forward.to.point.capsulepath")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!model.canSelect || model.selection == nil)

            if model.selection == nil, model.result != nil {
                Button("영역 다시 조정", action: model.editTrackedRegion)
                    .buttonStyle(.bordered)
                    .disabled(!model.canSelect)
            }
            if model.currentSample != nil, model.correctingFrame == nil {
                Button("이 프레임부터 수정", action: model.startCorrection)
                    .buttonStyle(.bordered)
                    .disabled(!model.canSelect)
            }
            if model.selection != nil || model.result != nil {
                Button("피사체 초기화", role: .destructive, action: model.resetSubject)
                    .buttonStyle(.bordered)
                    .disabled(model.isBusy)
            }

            if let progress = model.progress {
                ProgressView(value: Double(progress.processed), total: Double(progress.total))
                Text("\(progress.processed) / \(progress.total) 프레임")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button("추적 취소", role: .cancel, action: model.cancelTracking)
                    .buttonStyle(.bordered)
            }

            if model.result?.hasTrackedFrames == true {
                Divider()
                Toggle("피사체 고정", isOn: $model.isSubjectLockEnabled)
                    .disabled(model.isBusy)
                percentageSlider("고정 강도", value: $model.subjectLockStrength, range: 0...1)
                    .disabled(!model.isSubjectLockEnabled || model.isBusy)

                let canBalance = model.trackingPreview?.canBalanceApproach == true
                Toggle("접근 속도 보정", isOn: $model.isApproachBalanceEnabled)
                    .disabled(!canBalance || model.isBusy)
                if canBalance {
                    percentageSlider("속도 보정 강도", value: $model.approachBalanceStrength, range: 0...1)
                        .disabled(!model.isApproachBalanceEnabled || model.isBusy)
                    if model.isPlaying, model.isApproachBalanceEnabled {
                        detail("재생 속도", "\(model.playbackRate.formatted(.number.precision(.fractionLength(2))))×")
                    }
                } else {
                    Text("피사체 크기가 커지는 구간에서 사용할 수 있습니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if model.clip != nil {
                Divider()
                percentageSlider("안정화 줌", value: $model.previewZoom, range: 1...2.5)
                    .disabled(model.isBusy)
                plateControls
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(EditorPalette.surface, in: RoundedRectangle(cornerRadius: 8))
    }

    private var plateControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("번호판 가리기", systemImage: "rectangle.inset.filled")
                .font(.headline)
            Picker("가리기 방식", selection: $model.plateCover) {
                ForEach(PlateCover.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Button("번호판 자동 찾기") { model.scanPlates() }
                .buttonStyle(.bordered)
            Button("선택 영역도 가리기") { model.scanPlates(manual: true) }
                .buttonStyle(.bordered)
                .disabled(model.selection == nil || model.isPlaying)
            if model.plateMasks != nil {
                Button("가림 초기화", role: .destructive, action: model.clearPlateMasks)
                    .buttonStyle(.bordered)
            }
        }
        .disabled(model.isBusy)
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

    private var inspectorPanel: some View {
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
                Divider()
            }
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
                detail("전달 함수", metadata.transferFunction ?? "미표기")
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
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(EditorPalette.surface, in: RoundedRectangle(cornerRadius: 8))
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
