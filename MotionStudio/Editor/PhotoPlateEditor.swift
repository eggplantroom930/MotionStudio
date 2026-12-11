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
    let detected: [CGRect]
    // Core Image can read lazily from the Photos picker file.
    let file: MediaImport.StagedVideo

    static func open(_ file: MediaImport.StagedVideo) async throws -> Self {
        guard let image = CIImage(contentsOf: file.url, options: [.applyOrientationProperty: true]),
              !image.extent.isEmpty else { throw MediaError.unreadable }
        let scale = min(1, 1800 / max(image.extent.width, image.extent.height))
        let thumbnail = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return Self(original: image, thumbnail: thumbnail, detected: try PlateDetector.detect(in: thumbnail), file: file)
    }

    func preview(regions: [CGRect], cover: PlateCover) -> CGImage? {
        Self.context.createCGImage(
            PlateRedaction.render(thumbnail, regions: regions, cover: cover),
            from: thumbnail.extent
        )
    }

    func writeJPEG(regions: [CGRect], cover: PlateCover, to destination: URL) async throws {
        let rendered = PlateRedaction.render(original, regions: regions, cover: cover)
        try Self.context.writeJPEGRepresentation(
            of: rendered, to: destination, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
            options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.97]
        )
    }
}

struct PhotoPlateEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var item: PhotosPickerItem?
    @State private var photo: PlatePhoto?
    @State private var image: CGImage?
    @State private var cover: PlateCover = .mosaic
    @State private var regions: [CGRect] = []
    @State private var working = false
    @State private var message: String?
    @State private var errorMessage: String?
    @GestureState private var draft: CGRect?

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button("닫기") { dismiss() }
                Spacer()
                Text("사진 번호판 가리기").font(.headline)
                Spacer()
                PhotosPicker(selection: $item, matching: .images, preferredItemEncoding: .current) {
                    Label("사진 선택", systemImage: "photo.on.rectangle")
                }
                .disabled(working)
            }
            if let image {
                photoPreview(image)
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                HStack {
                    Picker("가리기 방식", selection: $cover) {
                        ForEach(PlateCover.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 260)
                    Button("영역 초기화") {
                        regions = photo?.detected ?? []
                        refresh()
                    }
                    Spacer()
                    Button("사진 앱에 저장", action: save)
                        .buttonStyle(.borderedProminent)
                        .disabled(regions.isEmpty)
                }
                .disabled(working)
            } else if !working {
                ContentUnavailableView("사진 선택", systemImage: "photo.on.rectangle",
                                       description: Text("한국 번호판을 자동으로 찾고, 드래그해 가릴 영역을 추가할 수 있습니다."))
                    .frame(maxHeight: .infinity)
            }
            if working { ProgressView().frame(maxHeight: image == nil ? .infinity : nil) }
            AppVersionView()
        }
        .padding(16)
        .background(EditorPalette.background.ignoresSafeArea())
        .tint(EditorPalette.accent)
        .onChange(of: cover) { refresh() }
        .task(id: item) {
            if let item { await load(item) }
        }
        .alert("작업 오류", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("확인") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .interactiveDismissDisabled(working)
    }

    private func photoPreview(_ image: CGImage) -> some View {
        GeometryReader { geometry in
            let scale = min(geometry.size.width / CGFloat(image.width), geometry.size.height / CGFloat(image.height))
            let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            Image(decorative: image, scale: 1)
                .resizable()
                .frame(width: size.width, height: size.height)
                .overlay(alignment: .topLeading) {
                    if let draft, !draft.isEmpty {
                        Rectangle().strokeBorder(EditorPalette.accent, lineWidth: 2)
                            .frame(width: draft.width, height: draft.height)
                            .offset(x: draft.minX, y: draft.minY)
                    }
                }
                .contentShape(Rectangle())
                .gesture(selection(in: size))
                .allowsHitTesting(!working)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func selection(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 5)
            .updating($draft) { drag, current, _ in current = rectangle(drag, in: size) }
            .onEnded { drag in
                let rect = rectangle(drag, in: size)
                guard !rect.isEmpty, size.width > 0, size.height > 0 else { return }
                regions.append(rect.applying(CGAffineTransform(scaleX: 1 / size.width, y: 1 / size.height)))
                refresh()
            }
    }

    private func rectangle(_ drag: DragGesture.Value, in size: CGSize) -> CGRect {
        CGRect(x: min(drag.startLocation.x, drag.location.x), y: min(drag.startLocation.y, drag.location.y),
               width: abs(drag.translation.width), height: abs(drag.translation.height))
            .intersection(CGRect(origin: .zero, size: size))
    }

    private func refresh() {
        image = photo?.preview(regions: regions, cover: cover)
        message = regions.isEmpty ? "번호판을 찾지 못했습니다. 가릴 부분을 드래그하세요."
            : "가림 영역 \(regions.count)개 · 드래그로 추가"
    }

    private func load(_ item: PhotosPickerItem) async {
        working = true
        defer { working = false }
        do {
            guard let selection = try await item.loadTransferable(type: SelectedImage.self) else {
                throw MediaError.unreadable
            }
            let next = try await PlatePhoto.open(selection.file)
            try Task.checkCancellation()
            photo = next
            regions = next.detected
            refresh()
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func save() {
        guard let photo, !working, !regions.isEmpty else { return }
        let regions = regions
        let cover = cover
        working = true
        Task {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
            defer {
                try? FileManager.default.removeItem(at: file)
                working = false
            }
            do {
                try await PhotoLibrarySave.authorize()
                try await photo.writeJPEG(regions: regions, cover: cover, to: file)
                try await PhotoLibrarySave.save(file, type: .photo)
                message = "사진 앱에 저장했습니다."
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
