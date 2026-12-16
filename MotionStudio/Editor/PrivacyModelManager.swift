import Charts
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class PrivacyDownloads: ObservableObject {
    @Published private(set) var active: PrivacyModel?
    @Published private(set) var progress: Double?
    @Published private(set) var pausedID: String?
    @Published private(set) var revision = 0
    @Published var error: String?
    private var task: URLSessionDownloadTask?
    private var polling: Task<Void, Never>?
    private var resume: Data?
    private var generation = UUID()

    func start(_ model: PrivacyModel, resume useResume: Bool = false) {
        guard active == nil, model.supported, let url = model.download else { return }
        let token = UUID()
        generation = token
        active = model
        progress = nil
        let completion: @Sendable (URL?, URLResponse?, Error?) -> Void = { [weak self] file, response, error in
            let result: Result<Void, Error> = Result {
                if let error { throw error }
                guard let file, let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw PrivacyModelError.invalidResponse
                }
                try PrivacyModelFiles.install(file, model: model)
            }
            Task { @MainActor in self?.finish(result, token: token) }
        }
        if useResume, pausedID == model.id, let resume {
            task = URLSession.shared.downloadTask(withResumeData: resume, completionHandler: completion)
        } else {
            task = URLSession.shared.downloadTask(with: url, completionHandler: completion)
        }
        self.resume = nil
        pausedID = nil
        task?.resume()
        polling = Task {
            while !Task.isCancelled, let task, generation == token {
                let total = task.countOfBytesExpectedToReceive
                progress = total > 0 ? min(1, Double(task.countOfBytesReceived) / Double(total)) : nil
                try? await Task.sleep(for: .milliseconds(180))
            }
        }
    }

    func pause() {
        guard let model = active, let running = task else { return }
        cancelState()
        let token = generation
        running.cancel { data in
            Task { @MainActor in
                guard self.generation == token else { return }
                self.resume = data
                self.pausedID = model.id
            }
        }
    }

    func cancel() {
        let running = task
        cancelState()
        running?.cancel()
    }

    func discardPaused() {
        generation = UUID()
        resume = nil
        pausedID = nil
    }

    func importModel(_ url: URL, for model: PrivacyModel) {
        guard active == nil else { return }
        active = model
        let token = UUID()
        generation = token
        Task.detached { [weak self] in
            let result: Result<Void, Error> = Result {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                try PrivacyModelFiles.install(url, model: model)
            }
            await self?.finish(result, token: token)
        }
    }

    func delete(_ model: PrivacyModel) {
        do {
            try PrivacyModelFiles.delete(model)
            revision += 1
        } catch { self.error = error.localizedDescription }
    }

    private func finish(_ result: Result<Void, Error>, token: UUID) {
        guard token == generation else { return }
        cancelState()
        switch result {
        case .success: revision += 1
        case .failure(let error): self.error = error.localizedDescription
        }
    }

    private func cancelState() {
        generation = UUID()
        polling?.cancel()
        polling = nil
        task = nil
        active = nil
        progress = nil
    }
}

struct PrivacyModelManager: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var downloads = PrivacyDownloads()
    @AppStorage("privacy-model-plate") private var plate = ""
    @AppStorage("privacy-model-face") private var face = ""
    @State private var kind: PrivacyKind = .plate
    @State private var importing = false
    @State private var importModel: PrivacyModel?
    @State private var importTrackingModel: CinematicTracker?
    @State private var installingTrackingModel = false
    @State private var confirmation: PrivacyModel?
    @State private var benchmark: PrivacyModel?
    @State private var benchmarkSize: BenchmarkSize = .hd
    @State private var benchmarkResults: [PrivacyBenchmark.Result] = []
    @State private var benchmarkTask: Task<Void, Never>?
    let clip: VideoClip?
    let frame: Int
    var cameraModel: Binding<TrackingMode>?
    var pointModel: Binding<CinematicTracker>?
    var onChange: () -> Void = {}

    private enum BenchmarkSize: String, CaseIterable, Identifiable {
        case sd = "720p", hd = "1080p", qhd = "1440p", uhd = "4K", sixK = "6000 × 4000", source = "열린 원본"
        var id: Self { self }
        var size: CGSize {
            switch self {
            case .sd: CGSize(width: 1280, height: 720)
            case .hd: CGSize(width: 1920, height: 1080)
            case .qhd: CGSize(width: 2560, height: 1440)
            case .uhd: CGSize(width: 3840, height: 2160)
            case .sixK: CGSize(width: 6000, height: 4000)
            case .source: .zero
            }
        }
    }

    private var selection: PrivacyModel { PrivacyModel.selected(for: kind) }
    private var models: [PrivacyModel] { kind == .face ? PrivacyModel.faces : PrivacyModel.plates }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("기능", selection: $kind) {
                        Text("번호판 감지").tag(PrivacyKind.plate)
                        Text("얼굴 감지").tag(PrivacyKind.face)
                    }.pickerStyle(.segmented)
                    LabeledContent("현재 사용 중", value: selection.title)
                    let installed = (PrivacyModel.plates + PrivacyModel.faces).filter { PrivacyModelFiles.installedURL(for: $0) != nil }
                    LabeledContent("설치된 감지 가중치", value: ByteCountFormatter.string(fromByteCount: installed.reduce(0) { $0 + $1.bytes }, countStyle: .file))
                    if let space = try? URL.applicationSupportDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                        .volumeAvailableCapacityForImportantUsage {
                        LabeledContent("사용 가능 공간", value: ByteCountFormatter.string(fromByteCount: space, countStyle: .file))
                    }
                } footer: {
                    Text("설치한 모델은 오프라인에서 실행됩니다. 1~6단계는 입력 크기와 연산 등급입니다. 기기에서 측정할 수 있습니다.")
                }
                ForEach(models, id: \.id) { model in
                    Section { modelCard(model) } header: { Text(model.title) }
                }
                if cameraModel != nil || pointModel != nil {
                    Section("카메라 및 포인트 추적") {
                        if let cameraModel {
                            Picker("기본 카메라 추적", selection: cameraModel) {
                                ForEach(TrackingMode.available) { Text($0.loadTitle).tag($0) }
                            }
                        }
                        if let pointModel {
                            Picker("시네마틱 포인트 모델", selection: pointModel) {
                                ForEach(CinematicTracker.available) { Text($0.loadTitle).tag($0) }
                            }
                            ForEach(([.openCVXFeat] + CinematicTracker.pointModels).filter { !CinematicTracker.available.contains($0) }) { model in
                                LabeledContent(model.loadTitle, value: "가중치 미포함")
                            }
                        }
                    }
                    #if MOTIONSTUDIO_AI
                    ForEach(CinematicTracker.flowModels) { engine in
                        Section(engine.title) {
                            if let package = OptionalTrackingModels.package(for: engine) {
                                let installed = engine.modelURL != nil
                                LabeledContent("상태", value: installed ? "설치됨" : "ONNX 파일 가져오기 가능")
                                LabeledContent("연산", value: "CPU · FP32 · 256 × 256")
                                LabeledContent("반복 횟수", value: "\(package.updates)")
                                LabeledContent("모델 크기", value: ByteCountFormatter.string(fromByteCount: package.bytes, countStyle: .file))
                                LabeledContent("라이선스", value: "BSD 3-Clause")
                                Link("공개 구현 · PyTorch Vision", destination: URL(string: "https://github.com/pytorch/vision/blob/v0.22.1/torchvision/models/optical_flow/raft.py")!)
                                Link("공식 변환 전 체크포인트", destination: package.checkpoint)
                                Button(installed ? "검증된 ONNX 다시 설치" : "검증된 ONNX 가져오기") {
                                    importTrackingModel = engine
                                    importModel = nil
                                    importing = true
                                }
                                if OptionalTrackingModels.installedURL(for: engine) != nil {
                                    Button("설치 파일 삭제", role: .destructive) {
                                        do {
                                            try OptionalTrackingModels.remove(engine)
                                            if engine.modelURL == nil, pointModel?.wrappedValue == engine {
                                                pointModel?.wrappedValue = .highest
                                            }
                                            onChange()
                                        } catch { downloads.error = error.localizedDescription }
                                    }
                                }
                            }
                        }
                        .disabled(installingTrackingModel)
                    }
                    #endif
                }
                Section("모델 연구") {
                    NavigationLink("연구 후보와 지원 상태") { ResearchModelCatalog() }
                }
                Section("이 iPad에서 벤치마크") {
                    Picker("시험 해상도", selection: $benchmarkSize) {
                        ForEach(BenchmarkSize.allCases.filter { $0 != .source || clip != nil }) { Text($0.rawValue).tag($0) }
                    }
                    Button("선택 모델 속도 측정") { runBenchmark(selection) }
                        .disabled(benchmarkTask != nil || !selection.supported ||
                                  (selection.requiresONNX && PrivacyModelFiles.installedURL(for: selection) == nil))
                    if let benchmark {
                        ProgressView("\(benchmark.title) 측정 중")
                        Button("측정 취소") { benchmarkTask?.cancel() }
                    }
                    if !benchmarkResults.isEmpty {
                        Chart(benchmarkResults) { result in
                            BarMark(x: .value("평균 밀리초", result.mean * 1000), y: .value("모델", result.model))
                        }
                        .frame(height: max(88, CGFloat(benchmarkResults.count) * 31))
                        .accessibilityLabel("모델 평균 처리 시간")
                    }
                    ForEach(benchmarkResults) { result in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(result.model) · \(result.resolution)").font(.headline)
                            Text(result.summary).font(.caption)
                        }
                    }
                }
            }
            .navigationTitle("AI 모델 관리")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("완료") { dismiss() } } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
                let detector = importModel
                let tracker = importTrackingModel
                importModel = nil
                importTrackingModel = nil
                switch result {
                case .success(let file):
                    if let detector { downloads.importModel(file, for: detector) }
                    if let tracker { installTrackingFile(file, for: tracker) }
                case .failure(let error): downloads.error = error.localizedDescription
                }
            }
            .confirmationDialog("고부하 모델을 선택할까요?", isPresented: Binding(get: { confirmation != nil }, set: {
                if !$0 { confirmation = nil }
            }), presenting: confirmation) { model in
                Button("이 모델 사용") { activate(model) }
            } message: { _ in
                Text("이 모델은 처리 시간과 메모리 사용량이 늘어날 수 있습니다. 기기 실측은 벤치마크에서 확인하세요.")
            }
            .alert("모델 작업 오류", isPresented: Binding(get: { downloads.error != nil }, set: {
                if !$0 { downloads.error = nil }
            })) { Button("확인") { downloads.error = nil } } message: { Text(downloads.error ?? "") }
            .onDisappear { benchmarkTask?.cancel() }
        }
    }

    private func installTrackingFile(_ url: URL, for engine: CinematicTracker) {
        installingTrackingModel = true
        Task {
            defer { installingTrackingModel = false }
            do {
                try await Task.detached { try OptionalTrackingModels.install(url, for: engine) }.value
                onChange()
            } catch { downloads.error = error.localizedDescription }
        }
    }

    @ViewBuilder private func modelCard(_ model: PrivacyModel) -> some View {
        let installed = !model.requiresONNX || PrivacyModelFiles.installedURL(for: model) != nil
        let selected = model.id == selection.id
        LabeledContent("등급", value: "Level \(model.level)")
        LabeledContent("버전 및 출처", value: "\(model.version) · \(model.publisher)")
        LabeledContent("라이선스", value: model.license)
        LabeledContent("추론 장치", value: model.requiresONNX ? "ONNX Runtime · CPU" : "Vision · 시스템 자동")
        if model.requiresONNX {
            LabeledContent("모델 입력", value: "\(model.edge) × \(model.edge)")
            LabeledContent("다운로드", value: ByteCountFormatter.string(fromByteCount: model.bytes, countStyle: .file))
        }
        if model.supported {
            LabeledContent("상태", value: selected ? (installed ? "현재 사용 중" : "선택됨 · 설치 필요") : (installed ? "설치됨" : "다운로드 가능"))
        } else {
            LabeledContent("상태", value: "이 빌드에 ONNX Runtime 없음")
        }
        if model.level >= 5 { Text("고부하 예상 · iPad M1 실측 전").font(.caption).foregroundStyle(.orange) }
        if model.backend == .ocr { Text("문자를 읽을 수 있는 번호판을 감지합니다.").font(.caption) }
        if model.backend == .yunet { Text("실험적 지원 · OpenCV Zoo 가중치").font(.caption) }
        if installed && !selected && model.supported {
            Button("이 모델 사용") {
                if model.level >= 5 { confirmation = model } else { activate(model) }
            }
        }
        if downloads.active == model {
            if let progress = downloads.progress { ProgressView(value: progress) } else { ProgressView("파일 확인 중") }
            HStack {
                Button("일시정지", action: downloads.pause).buttonStyle(.borderless)
                Button("취소", role: .cancel, action: downloads.cancel).buttonStyle(.borderless)
            }
        } else if model.supported && model.requiresONNX && downloads.active == nil {
            if downloads.pausedID == model.id {
                Button("다운로드 이어서") { downloads.start(model, resume: true) }
                Button("다운로드 취소") { downloads.discardPaused() }
            } else {
                Button(installed ? "공식 파일 다시 설치" : "모델 다운로드") { downloads.start(model) }
                Button("동일 모델 파일 가져오기") { importModel = model; importing = true }
            }
            if let file = PrivacyModelFiles.installedURL(for: model), file != PrivacyModelFiles.bundledURL(for: model) {
                Button("다운로드한 파일 삭제", role: .destructive) { downloads.delete(model) }
            }
        }
    }

    private func activate(_ model: PrivacyModel) {
        if model.kind == .plate { plate = model.id } else { face = model.id }
        onChange()
    }

    private func runBenchmark(_ model: PrivacyModel) {
        let resolution = benchmarkSize.size
        let source = benchmarkSize == .source ? clip : nil
        benchmark = model
        benchmarkTask = Task {
            defer { benchmark = nil; benchmarkTask = nil }
            do {
                let result = try await PrivacyBenchmark.run(model, resolution: resolution, clip: source, frame: frame)
                benchmarkResults.removeAll { $0.id == result.id }
                benchmarkResults.append(result)
            } catch is CancellationError { }
            catch { downloads.error = error.localizedDescription }
        }
    }
}
