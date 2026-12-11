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

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 940 && geometry.size.width > geometry.size.height
            VStack(spacing: 12) {
                header
                if wide {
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
            }
            .padding(12)
        }
        .background(EditorPalette.background.ignoresSafeArea())
        .tint(EditorPalette.accent)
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
        .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: exportName) { result in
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
                    Label("사진 앱", systemImage: "photo.on.rectangle")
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
            .disabled(model.isTracking || model.isImporting)
            Button(action: export) {
                Label("JSON 내보내기", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.result == nil || model.isTracking || model.isImporting)
        }
        .buttonStyle(.bordered)
    }

    private var viewer: some View {
        Viewer(
            model: model,
            openPhotos: { pickingPhotoVideo = true },
            openFiles: { importing = true }
        )
    }

    private var toolsPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("트래킹", systemImage: "scope")
                .font(.headline)
            Text(model.status)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                model.beginTracking()
            } label: {
                Label("정방향 추적", systemImage: "point.forward.to.point.capsulepath")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!model.canSelect || model.selection == nil)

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
                    .disabled(model.isTracking || model.isImporting)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("보정 강도")
                        Spacer()
                        Text(model.subjectLockStrength.formatted(.percent.precision(.fractionLength(0))))
                            .monospacedDigit()
                    }
                    .font(.subheadline)
                    Slider(value: $model.subjectLockStrength, in: 0...1, step: 0.01)
                        .accessibilityLabel("보정 강도")
                        .accessibilityValue(model.subjectLockStrength.formatted(.percent.precision(.fractionLength(0))))
                }
                .disabled(!model.isSubjectLockEnabled || model.isTracking || model.isImporting)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(EditorPalette.surface, in: RoundedRectangle(cornerRadius: 8))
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

    private func export() {
        guard let result = model.result else { return }
        do {
            document = try TrackingDocument(result)
            exporting = true
        } catch {
            model.showError(error)
        }
    }
}
