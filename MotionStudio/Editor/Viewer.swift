import AVFoundation
import SwiftUI

struct Viewer: View {
    @ObservedObject var model: EditorModel
    let cinematicTools: Bool
    let privacyTools: Bool
    let openPhotos: () -> Void
    let openFiles: () -> Void
    @GestureState private var dragSelection: SubjectSelection?
    @GestureState private var dragPoint: CGPoint?
    @GestureState private var dragging = false
    @State private var inspection = InspectionViewport()
    @State private var magnifying = false
    @State private var holdingOriginal = false
    @State private var keyboardOriginal = false
    @State private var clean = false
    @State private var gestureInterrupted = false
    @State private var editingMask: UUID?
    @State private var maskPreview: MaskPreview?

    private struct MaskPreview {
        let request: MaskPreviewRequest
        let image: CGImage
    }

    private struct MaskPreviewRequest: Equatable {
        let edited: ObjectIdentifier
        let original: ObjectIdentifier
        let mask: UUID
    }

    private var comparing: Bool { holdingOriginal || keyboardOriginal }
    private var inspecting: Bool { magnifying || comparing || clean }
    private var maskPreviewRequest: MaskPreviewRequest? {
        guard privacyTools, !model.isPlaying, let mask = editingMask ?? model.privacySelection,
              let result = model.preview, let original = model.originalPreview else { return nil }
        return MaskPreviewRequest(edited: ObjectIdentifier(result), original: ObjectIdentifier(original), mask: mask)
    }

    private var editableSelection: SubjectSelection? {
        if let draft = model.cinematicSelectionDraft { return draft.region }
        return model.subjectSelection
    }

    var body: some View {
        GeometryReader { geometry in
            if model.isImporting {
                ProgressView("영상을 가져오는 중")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.playheadGap != nil {
                ContentUnavailableView("빈 구간", systemImage: "rectangle.dashed")
            } else if let clip = model.clip {
                let size = fittedSize(clip.geometry.displaySize, in: geometry.size)
                let picking = model.cinematicSelectionDraft != nil
                let tracking = picking ? nil : model.playbackSubject
                let strength = model.effectiveLockStrength
                let viewport = picking ? StabilizationViewport(zoom: 1, edges: .black) : model.stabilizationViewport
                let showAnchor = !privacyTools && (cinematicTools || model.pointPicker != nil ||
                    model.framing.placement != .original || model.framing.subject != CGPoint(x: 0.5, y: 0.5))
                ZStack {
                    if model.isPlaying {
                        PlayerSurface(player: model.player, tracking: tracking, strength: strength, viewport: viewport,
                                      compositesViewport: model.compositesPlaybackViewport, framing: model.framing,
                                      cameraMotion: model.activeCameraMotion, cameraStrength: model.cameraStrength,
                                      cinematicPlan: model.activeCinematicPlan, cinematicZoomLimit: model.cinematicZoomLimit,
                                      showOutlines: !clean, showAnchor: showAnchor)
                    } else if let frame = model.preview {
                        let trackingFrame = model.currentTime.flatMap {
                            tracking?.frame(at: $0, strength: strength, cropMargin: viewport.cropMargin,
                                            framing: model.framing, zoom: viewport.zoom)
                        }
                        let camera = picking ? nil : model.currentTime.flatMap {
                            model.activeCameraMotion?.translation(at: $0, strength: model.cameraStrength,
                                                                  margin: viewport.cropMargin, framing: model.framing)
                        }
                        let cinematic = picking ? nil : model.currentTime.flatMap {
                            model.activeCinematicPlan?.transform(at: $0, zoomLimit: model.cinematicZoomLimit)
                        }
                        let transform = cinematic ?? viewport.transform(translation: camera ?? trackingFrame?.translation ?? .zero)
                        let saved = model.cinematicTarget.flatMap { $0.frameIndex == model.frameIndex ? $0.selection : nil }
                        let selected = dragSelection ?? (cinematicTools && !picking ? saved : editableSelection)
                        let region = (selected?.bounds ?? trackingFrame?.region).map(transform.visibleRegion)
                        let outline = (selected == nil ? trackingFrame?.outline : selected?.trackingOutline)?.map(transform.visiblePoint(for:))
                        let original = comparing ? model.originalPreview : nil
                        let unmasked = editingMask != nil && maskPreview?.request == maskPreviewRequest ? maskPreview?.image : nil
                        FrameViewportView(image: original ?? unmasked ?? frame,
                                          transform: original != nil ? ViewportTransform(translation: .zero, zoom: 1) : transform,
                                          edges: original != nil ? .black : viewport.edges)

                        if let region, !privacyTools, !clean, !comparing {
                            RegionOutline(region: region, outline: outline, size: size,
                                          isSelection: selected != nil && (!cinematicTools || picking),
                                          vertexHandles: selected?.shape.editsVertices == true)
                        }
                        if !clean && !comparing && showAnchor {
                            if let subject = trackingFrame?.subjectPoint {
                                marker("scope", at: transform.visiblePoint(for: subject), in: size, color: .yellow, zoom: transform.zoom)
                            }
                            if let target = trackingFrame?.destination, cinematic == nil, camera == nil, model.framing.placement != .original {
                                marker("plus.circle", at: target, in: size, color: EditorPalette.accent, zoom: transform.zoom)
                            }
                        }
                        if let dragPoint, !inspecting {
                            marker("plus.viewfinder", at: dragPoint, in: size, color: .white, zoom: transform.zoom)
                        }
                        if model.canSelect, privacyTools, !clean, !comparing {
                            PrivacyCanvas(objects: model.privacyObjects, frame: model.frameIndex, selection: model.privacySelection,
                                          drawing: model.privacyDrawing, size: size, transform: transform,
                                          select: { model.privacySelection = $0 }, finished: { shape in
                                              if model.privacyDrawing != nil { model.createPrivacyMask(shape) }
                                              else { model.editPrivacyShape(shape) }
                                          }, inspecting: magnifying, editingMask: { editingMask = $0 })
                        } else if model.canSelect, !privacyTools, !clean, !comparing, model.pointPicker != nil {
                            Color.clear.contentShape(Rectangle())
                                .gesture(pointGesture(in: size, transform: transform))
                                .accessibilityHidden(true)
                        } else if model.canSelect && !privacyTools && !clean && !comparing && (picking ? model.canPickCinematicTarget : !cinematicTools) {
                            Color.clear
                                .contentShape(Rectangle())
                                .gesture(selectionGesture(in: size, transform: transform))
                                .accessibilityHidden(true)
                        }
                    } else if model.previewLoading {
                        ProgressView("프레임 읽는 중")
                    } else if let error = model.previewError {
                        ContentUnavailableView {
                            Label("프레임을 열 수 없습니다", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text(error)
                        } actions: {
                            Button("다시 읽기", action: model.retryPreview).buttonStyle(.bordered)
                        }
                    }
                }
                .frame(width: size.width, height: size.height)
                .modifier(InspectionGestures(size: size, viewport: $inspection, magnifying: $magnifying,
                                            showingOriginal: $holdingOriginal, canCompare: !model.isBusy))
                .overlay(alignment: .topTrailing) {
                    InspectionButtons(clean: $clean, viewport: $inspection, keyboardOriginal: $keyboardOriginal)
                }
                .overlay(alignment: .topLeading) {
                    if comparing, model.originalPreview != nil {
                        Text("원본").font(.caption.weight(.semibold)).padding(6)
                            .background(.regularMaterial, in: .capsule).padding(8)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("영상 열기", systemImage: "film.stack")
                } actions: {
                    Button("사진 앱에서 가져오기", action: openPhotos)
                        .buttonStyle(.borderedProminent)
                    Button("파일 앱에서 가져오기", action: openFiles)
                        .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: model.clip?.asset.url) { _, _ in
            inspection = InspectionViewport()
            keyboardOriginal = false
            editingMask = nil
        }
        .onChange(of: magnifying) { _, value in if value && dragging { gestureInterrupted = true } }
        .onChange(of: dragging) { _, value in if !value { gestureInterrupted = false } }
        .onChange(of: comparing) { _, value in
            if value && model.isPlaying { model.pause() }
        }
        .onChange(of: model.isPlaying) { _, value in
            if value { keyboardOriginal = false }
        }
        .task(id: maskPreviewRequest) {
            guard let request = maskPreviewRequest, let clip = model.clip, let original = model.originalPreview else {
                maskPreview = nil
                return
            }
            let document = model.plateMasks
            let index = model.frameIndex
            let image = try? await PreviewFrame.applyingPrivacy(to: original, masks: document?.masks(at: index) ?? [],
                                                               cover: model.plateCover, layers: document?.layers(at: index, excluding: request.mask) ?? [],
                                                               sourceSize: clip.geometry.displaySize)
            if !Task.isCancelled, let image { maskPreview = MaskPreview(request: request, image: image) }
        }
        .background(.black.opacity(0.72))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(EditorPalette.line).allowsHitTesting(false) }
    }

    private func marker(_ icon: String, at point: CGPoint, in size: CGSize, color: Color, zoom: CGFloat) -> some View {
        Image(systemName: icon)
            .font(.system(size: 21 * zoom, weight: .semibold))
            .foregroundStyle(color)
            .shadow(color: .black, radius: 2)
            .position(x: point.x * size.width, y: point.y * size.height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func pointGesture(in size: CGSize, transform: ViewportTransform) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { _ in if magnifying { gestureInterrupted = true } }
            .updating($dragPoint) { value, point, _ in
                if !inspecting { point = normalized(value.location, in: size) }
            }
            .onEnded { value in
                guard !inspecting, !gestureInterrupted else { gestureInterrupted = false; return }
                model.pickPoint(inViewport: normalized(value.location, in: size), transform: transform)
            }
    }

    private func normalized(_ point: CGPoint, in size: CGSize) -> CGPoint {
        StabilizationFraming.unitPoint(CGPoint(x: point.x / max(1, size.width), y: point.y / max(1, size.height)))
    }

    private func selectionGesture(in size: CGSize, transform: ViewportTransform) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { _ in if magnifying { gestureInterrupted = true } }
            .updating($dragSelection) { drag, region, _ in
                if !inspecting { region = self.region(from: drag, in: size, transform: transform) }
            }
            .onEnded {
                guard !inspecting, !gestureInterrupted else { gestureInterrupted = false; return }
                if let selected = region(from: $0, in: size, transform: transform) { model.select(selected) }
            }
    }

    private func region(from drag: DragGesture.Value, in size: CGSize, transform: ViewportTransform) -> SubjectSelection? {
        guard size.width > 0, size.height > 0 else { return nil }
        let start = drag.startLocation
        let end = drag.location
        let selection = editableSelection
        let startVisible = CGPoint(x: start.x / size.width, y: start.y / size.height)
        let endVisible = CGPoint(x: end.x / size.width, y: end.y / size.height)
        let startSource = transform.sourcePoint(for: startVisible)
        let endSource = transform.sourcePoint(for: endVisible)
        let minimum = CGSize(width: 8 / (size.width * transform.zoom), height: 8 / (size.height * transform.zoom))
        let operation: RegionSelection.Drag
        if let selection, selection.shape.editsVertices {
            let distances = selection.vertices.map { vertex in
                let point = transform.visiblePoint(for: vertex)
                return hypot((point.x - startVisible.x) * size.width, (point.y - startVisible.y) * size.height)
            }
            let bounds = transform.visibleRegion(for: selection.bounds)
            let handleRadius = min(20, max(8, min(bounds.width * size.width, bounds.height * size.height) / 4))
            if let closest = distances.indices.min(by: { distances[$0] < distances[$1] }), distances[closest] <= handleRadius {
                return selection.movingVertex(closest, by: CGPoint(x: endSource.x - startSource.x, y: endSource.y - startSource.y))
            }
            operation = selection.contains(startSource) ? .move : .draw
        } else {
            operation = RegionSelection.drag(at: startVisible, in: selection.map { transform.visibleRegion(for: $0.bounds) },
                                             tolerance: CGSize(width: 20 / size.width, height: 20 / size.height))
        }
        let box: CGRect
        if case .draw = operation, hypot(end.x - start.x, end.y - start.y) < 8 {
            let edge = min(size.width, size.height) * 0.13
            let tap = CGRect(x: (start.x - edge / 2) / size.width, y: (start.y - edge / 2) / size.height,
                             width: edge / size.width, height: edge / size.height)
            box = transform.sourceRegion(for: tap)
        } else {
            box = RegionSelection.update(operation, region: selection?.bounds, start: startSource, end: endSource, minimum: minimum)
        }
        guard !box.isEmpty else { return nil }
        if case .draw = operation {
            return SubjectSelection(shape: model.cinematicSelectionDraft?.shape ?? model.selectionShape, bounds: box)
        }
        return selection?.fitted(to: box)
    }

    private func fittedSize(_ source: CGSize, in available: CGSize) -> CGSize {
        let scale = min(available.width / source.width, available.height / source.height)
        return CGSize(width: source.width * scale, height: source.height * scale)
    }
}

private struct RegionOutline: View {
    let region: CGRect
    let outline: [CGPoint]?
    let size: CGSize
    let isSelection: Bool
    let vertexHandles: Bool

    var body: some View {
        let color = isSelection ? Color.yellow : EditorPalette.accent
        ZStack {
            if let outline, let first = outline.first {
                Path { path in
                    path.move(to: screenPoint(first))
                    for point in outline.dropFirst() { path.addLine(to: screenPoint(point)) }
                    path.closeSubpath()
                }
                .stroke(color, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
            } else {
                RoundedRectangle(cornerRadius: 2)
                    .stroke(color, lineWidth: 2)
                    .frame(width: region.width * size.width, height: region.height * size.height)
                    .position(x: region.midX * size.width, y: region.midY * size.height)
            }
            if isSelection {
                let handles = vertexHandles ? (outline ?? []) : boxHandles
                ForEach(handles.indices, id: \.self) { index in
                    Circle().fill(color)
                        .overlay { Circle().strokeBorder(.black.opacity(0.65), lineWidth: 1) }
                        .frame(width: 10, height: 10)
                        .position(screenPoint(handles[index]))
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var boxHandles: [CGPoint] {
        let x = [region.minX, region.midX, region.maxX]
        let y = [region.minY, region.midY, region.maxY]
        return [CGPoint(x: x[0], y: y[0]), CGPoint(x: x[1], y: y[0]), CGPoint(x: x[2], y: y[0]),
                CGPoint(x: x[0], y: y[1]), CGPoint(x: x[2], y: y[1]),
                CGPoint(x: x[0], y: y[2]), CGPoint(x: x[1], y: y[2]), CGPoint(x: x[2], y: y[2])]
    }

    private func screenPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x * size.width, y: point.y * size.height)
    }
}
