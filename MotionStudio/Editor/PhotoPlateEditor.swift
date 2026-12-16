import CoreImage
import CoreTransferable
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

private struct SelectedImage: Transferable {
    let file: MediaImport.StagedVideo

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) {
            SelectedImage(file: try MediaImport.stage($0.file))
        }
    }
}

private struct PlatePhoto {
    private static let context = CIContext(options: [.cacheIntermediates: false])
    let original: CIImage
    let thumbnail: CIImage
    let file: MediaImport.StagedVideo

    static func open(_ file: MediaImport.StagedVideo) async throws -> Self {
        guard let image = CIImage(contentsOf: file.url, options: [.applyOrientationProperty: true]),
              !image.extent.isEmpty else { throw MediaError.unreadable }
        let scale = min(1, 1800 / max(image.extent.width, image.extent.height))
        let thumbnail = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return Self(original: image, thumbnail: thumbnail, file: file)
    }

    func preview(document: PlateTrackResult, excluding mask: UUID? = nil) async -> CGImage? {
        Self.context.createCGImage(render(in: thumbnail, document: document, excluding: mask), from: thumbnail.extent)
    }

    func scan(model: PrivacyModel, settings: PrivacyAnalysis) async throws -> [PrivacyDetection] {
        try PrivacyDetector(model: model).detect(in: original, settings: settings)
    }

    func foreground(around selection: PrivacyShape) async throws -> PrivacyShape? {
        try PrivacySegmentation.foreground(in: original, around: selection)
    }

    func writePNG(document: PlateTrackResult, to destination: URL) async throws {
        let image = render(in: original, document: document)
        let knownSDR = [CGColorSpace.sRGB, CGColorSpace.displayP3, CGColorSpace.adobeRGB1998].map { $0 as String }
        let profile = original.colorSpace
        let profileName = profile?.name.map { $0 as String }
        let space = profileName.map(knownSDR.contains) == true ? profile : CGColorSpace(name: CGColorSpace.sRGB)
        try Self.context.writePNGRepresentation(of: image, to: destination, format: .RGBA16,
                                                 colorSpace: space ?? CGColorSpaceCreateDeviceRGB())
    }

    private func render(in image: CIImage, document: PlateTrackResult, excluding mask: UUID? = nil) -> CIImage {
        PlateRedaction.render(image, regions: [], cover: .mosaic, layers: document.layers(at: 0, excluding: mask), sourceSize: original.extent.size)
    }
}

struct PhotoPlateEditor: View {
    @Environment(\.dismiss) private var dismiss
    private struct PickedPhoto: Equatable {
        let id = UUID()
        let item: PhotosPickerItem
    }

    private struct MaskRender: Equatable {
        let revision: UUID
        let mask: UUID
    }

    @State private var pickedItems: [PhotosPickerItem] = []
    @State private var isPicking = false
    @State private var openedInitialPicker = false
    @State private var pendingPhoto: PickedPhoto?
    @State private var photo: PlatePhoto?
    @State private var image: CGImage?
    @State private var original: CGImage?
    @State private var revision = UUID()
    @State private var maskRender: MaskRender?
    @State private var editImage: CGImage?
    @State private var inspection = InspectionViewport()
    @State private var clean = false
    @State private var magnifying = false
    @State private var holdingOriginal = false
    @State private var keyboardOriginal = false
    @State private var editingMask: UUID?
    @State private var document = PlateTrackResult()
    @State private var selection: UUID?
    @State private var drawing: PrivacyShape.Form?
    @State private var settings = PrivacyAnalysis(tiles: 2)
    @State private var showingModels = false
    @State private var modelRevision = 0
    @State private var working = false
    @State private var confirmingSave = false
    @State private var task: Task<Void, Never>?
    @State private var message: String?
    @State private var errorMessage: String?
    @State private var undo: [PlateTrackResult] = []
    @State private var redo: [PlateTrackResult] = []

    private var comparing: Bool { holdingOriginal || keyboardOriginal }

    private var requestedMaskRender: MaskRender? {
        (editingMask ?? selection).map { MaskRender(revision: revision, mask: $0) }
    }

    private var selected: PrivacyMask? { (document.objects ?? []).first { $0.id == selection } }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button("닫기") { dismiss() }
                Spacer()
                Text("사진 가림 편집").font(.headline)
                Spacer()
                Button("AI 모델", systemImage: "cpu") { showingModels = true }.labelStyle(.iconOnly)
                Button("사진 선택", systemImage: "photo.on.rectangle") { isPicking = true }
                .disabled(working)
            }
            if let image {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        photoPreview(image).frame(minWidth: 440)
                        controls.frame(width: 272)
                    }
                    VStack(spacing: 12) {
                        photoPreview(image).frame(minHeight: 220)
                        controls.frame(maxHeight: 275)
                    }
                }
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            } else if !working {
                ContentUnavailableView("사진 선택", systemImage: "photo.on.rectangle",
                                       description: Text("번호판이나 얼굴을 찾아 가리거나, 마스크를 직접 그릴 수 있습니다."))
                    .frame(maxHeight: .infinity)
            }
            if working {
                HStack {
                    ProgressView("사진 처리 중")
                    if let task { Button("취소", role: .cancel) { task.cancel() } }
                }.frame(maxHeight: image == nil ? .infinity : nil)
            }
            AppVersionView()
        }
        .padding(16)
        .background(EditorPalette.background.ignoresSafeArea())
        .tint(EditorPalette.accent)
        .sheet(isPresented: $showingModels) {
            PrivacyModelManager(clip: nil, frame: 0, onChange: { modelRevision += 1 })
        }
        .photosPicker(isPresented: $isPicking, selection: $pickedItems, maxSelectionCount: 1,
                      selectionBehavior: .continuous, matching: .images, preferredItemEncoding: .current)
        .onChange(of: pickedItems) { _, items in
            guard let item = items.first else { return }
            isPicking = false
            pendingPhoto = PickedPhoto(item: item)
            pickedItems.removeAll()
        }
        .task {
            if !openedInitialPicker {
                openedInitialPicker = true
                isPicking = true
            }
        }
        .task(id: pendingPhoto) {
            if let request = pendingPhoto { await load(request) }
        }
        .onChange(of: document) { _, _ in revision = UUID() }
        .task(id: revision) {
            guard let photo else { return }
            let next = await photo.preview(document: document)
            if !Task.isCancelled, let next { image = next }
        }
        .task(id: requestedMaskRender) {
            guard let request = requestedMaskRender, let photo else {
                maskRender = nil
                editImage = nil
                return
            }
            let next = await photo.preview(document: document, excluding: request.mask)
            if !Task.isCancelled, let next {
                editImage = next
                maskRender = request
            }
        }
        .alert("작업 오류", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("확인") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
        .confirmationDialog("가림 결과를 사진 앱에 저장할까요?", isPresented: $confirmingSave, titleVisibility: .visible) {
            Button("확인 후 PNG 저장", action: save)
            Button("취소", role: .cancel) {}
        } message: {
            Text("사진에 빠진 영역이 없는지 확인하세요. 원본 크기의 PNG 복사본을 저장합니다. HDR 원본은 SDR로 저장될 수 있습니다.")
        }
        .interactiveDismissDisabled(working)
    }

    private func photoPreview(_ image: CGImage) -> some View {
        GeometryReader { geometry in
            let scale = min(geometry.size.width / CGFloat(image.width), geometry.size.height / CGFloat(image.height))
            let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            let unmasked = editingMask != nil && maskRender == requestedMaskRender ? editImage : nil
            let displayed = comparing ? original ?? image : unmasked ?? image
            Image(decorative: displayed, scale: 1)
                .resizable()
                .frame(width: size.width, height: size.height)
                .overlay {
                    if !clean && !comparing {
                        PrivacyCanvas(objects: document.objects ?? [], frame: 0, selection: selection, drawing: drawing,
                                      size: size, transform: .init(translation: .zero, zoom: 1),
                                      select: { selection = $0 }, finished: saveShape, inspecting: magnifying,
                                      editingMask: { editingMask = $0 })
                            .allowsHitTesting(!working)
                    }
                }
                .modifier(InspectionGestures(size: size, viewport: $inspection, magnifying: $magnifying,
                                             showingOriginal: $holdingOriginal, canCompare: !working))
                .overlay(alignment: .topTrailing) {
                    InspectionButtons(clean: $clean, viewport: $inspection, keyboardOriginal: $keyboardOriginal)
                }
                .overlay(alignment: .topLeading) {
                    if comparing {
                        Text("원본").font(.caption.weight(.semibold)).padding(6)
                            .background(.regularMaterial, in: .capsule).padding(8)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var controls: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ControlGroup {
                    Button("번호판 찾기", systemImage: "car") { scan(.plate) }
                    Button("얼굴 찾기", systemImage: "person.crop.square") { scan(.face) }
                }.id(modelRevision)
                DisclosureGroup("감지 설정") {
                    Stepper("타일 열 \(settings.tiles)", value: $settings.tiles, in: 1...4)
                    Toggle("관심 영역 다시 검사", isOn: $settings.refineDetections)
                    Text(PrivacyModel.selected(for: .plate).title + " · " + PrivacyModel.selected(for: .face).title)
                        .font(.caption2).foregroundStyle(.secondary)
                }
                HStack {
                    Menu("새 마스크", systemImage: "plus") {
                        ForEach(PrivacyShape.Form.allCases) { form in
                            Button(form.title) { drawing = form }
                        }
                    }
                    Spacer()
                    Button("되돌리기", systemImage: "arrow.uturn.backward") {
                        if let previous = undo.popLast() { redo.append(document); document = previous }
                    }.labelStyle(.iconOnly).disabled(undo.isEmpty)
                    Button("다시 실행", systemImage: "arrow.uturn.forward") {
                        if let next = redo.popLast() { undo.append(document); document = next }
                    }.labelStyle(.iconOnly).disabled(redo.isEmpty)
                }
                if let drawing { Text("\(drawing.title) 그리기").font(.caption).foregroundStyle(.secondary) }
                ForEach(document.objects ?? []) { mask in
                    HStack {
                        Button { selection = mask.id; drawing = nil } label: {
                            Label(mask.name, systemImage: selection == mask.id ? "smallcircle.filled.circle" : "circle")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain)
                        Button(mask.enabled ? "숨기기" : "표시", systemImage: mask.enabled ? "eye" : "eye.slash") {
                            update(mask.id) { $0.enabled.toggle() }
                        }.labelStyle(.iconOnly)
                    }
                }
                if let mask = selected, let shape = mask.sample(at: 0)?.shape {
                    Divider()
                    TextField("마스크 이름", text: Binding(get: { mask.name }, set: { name in update(mask.id) { $0.name = name } }))
                    PrivacyGeometryControls(shape: shape, change: saveShape)
                    Button("Vision 전경 분할", systemImage: "person.and.background.dotted") { segment(mask, shape: shape) }
                    PrivacyEffectControls(effect: Binding(get: { mask.effect }, set: { effect in update(mask.id) { $0.effect = effect } }))
                    Button("선택 마스크 삭제", role: .destructive) {
                        var next = document
                        next.objects?.removeAll { $0.id == mask.id }
                        install(next)
                    }
                }
                Button("사진 앱에 PNG 저장", systemImage: "square.and.arrow.down") { confirmingSave = true }
                    .buttonStyle(.borderedProminent).disabled(!document.hasDetections)
            }
            .padding(8)
        }
        .disabled(working)
    }

    private func install(_ next: PlateTrackResult) {
        undo.append(document)
        if undo.count > 24 { undo.removeFirst() }
        redo.removeAll()
        document = next
    }

    private func update(_ id: UUID, _ edit: (inout PrivacyMask) -> Void) {
        var next = document
        guard let index = next.objects?.firstIndex(where: { $0.id == id }) else { return }
        edit(&next.objects![index])
        install(next)
    }

    private func saveShape(_ shape: PrivacyShape) {
        let sample = PrivacySample(frame: 0, shape: shape, confidence: nil, state: .manual)
        if drawing == nil, let selected { update(selected.id) { $0.set(sample) }; return }
        let mask = PrivacyMask(name: "수동 마스크 \((document.objects?.count ?? 0) + 1)", kind: .object, samples: [sample])
        var next = document
        next.objects = (next.objects ?? []) + [mask]
        install(next)
        selection = mask.id
        drawing = nil
    }

    private func load(_ request: PickedPhoto) async {
        working = true
        defer { if pendingPhoto?.id == request.id { working = false } }
        do {
            guard let picked = try await request.item.loadTransferable(type: SelectedImage.self) else { throw MediaError.unreadable }
            let next = try await PlatePhoto.open(picked.file)
            let clean = PlateTrackResult()
            guard let preview = await next.preview(document: clean) else { throw MediaError.unreadable }
            try Task.checkCancellation()
            guard pendingPhoto?.id == request.id else { return }
            photo = next
            document = clean
            original = preview
            image = preview
            revision = UUID()
            inspection = InspectionViewport()
            keyboardOriginal = false
            editingMask = nil
            selection = nil
            drawing = nil
            undo = []
            redo = []
            message = nil
        } catch is CancellationError { }
        catch { errorMessage = error.localizedDescription }
    }

    private func scan(_ kind: PrivacyKind) {
        guard let photo, !working else { return }
        let model = PrivacyModel.selected(for: kind)
        let options = settings
        working = true
        task = Task {
            defer { working = false; task = nil }
            do {
                let found = try await photo.scan(model: model, settings: options)
                try Task.checkCancellation()
                let objects = found.enumerated().map { index, detection in
                    let box = detection.bounds
                    let shape = PrivacyShape(box.insetBy(dx: -box.width * 0.09, dy: -box.height * 0.19),
                                             form: kind == .face ? .ellipse : .quad)
                    return PrivacyMask(name: "\(kind.title) \(index + 1)", kind: kind,
                                       samples: [PrivacySample(frame: 0, shape: shape, confidence: detection.confidence, state: .detected)])
                }
                var next = document
                next.mergeAnalysis(PlateTrackResult(objects: objects, coverage: [PrivacyCoverage(kind: kind, frames: 0...0, roi: nil)]))
                install(next)
                message = found.isEmpty ? "\(kind.title)을 찾지 못했습니다. 빠진 영역을 직접 추가하세요."
                    : "\(kind.title) \(found.count)개 발견 · 가림 범위를 확인하세요."
            } catch is CancellationError { }
            catch { errorMessage = error.localizedDescription }
        }
    }

    private func segment(_ mask: PrivacyMask, shape: PrivacyShape) {
        guard let photo, !working else { return }
        working = true
        task = Task {
            defer { task = nil; working = false }
            do {
                guard let contour = try await photo.foreground(around: shape) else {
                    message = "마스크 중앙에서 전경 객체를 찾지 못했습니다."
                    return
                }
                try Task.checkCancellation()
                update(mask.id) { $0.set(PrivacySample(frame: 0, shape: contour, confidence: nil, state: .manual)) }
            } catch is CancellationError { }
            catch { errorMessage = error.localizedDescription }
        }
    }

    private func save() {
        guard let photo, !working, document.hasDetections else { return }
        let edits = document
        working = true
        Task {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
            defer {
                try? FileManager.default.removeItem(at: file)
                working = false
            }
            do {
                try await PhotoLibrarySave.authorize()
                try await photo.writePNG(document: edits, to: file)
                try await PhotoLibrarySave.save(file, type: .photo)
                message = "원본 크기의 PNG를 사진 앱에 저장했습니다."
            } catch { errorMessage = error.localizedDescription }
        }
    }
}
