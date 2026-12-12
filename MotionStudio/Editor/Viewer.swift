import AVFoundation
import SwiftUI

struct Viewer: View {
    @ObservedObject var model: EditorModel
    let openPhotos: () -> Void
    let openFiles: () -> Void
    @GestureState private var dragRegion: CGRect?

    var body: some View {
        GeometryReader { geometry in
            if model.isImporting {
                ProgressView("영상을 가져오는 중")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let clip = model.clip {
                let size = fittedSize(clip.geometry.displaySize, in: geometry.size)
                let tracking = model.trackingPreview
                let strength = model.effectiveLockStrength
                let viewport = model.stabilizationViewport
                ZStack {
                    if model.isPlaying {
                        PlayerSurface(player: model.player, tracking: tracking, strength: strength, viewport: viewport)
                    } else if let frame = model.preview {
                        let trackingFrame = model.currentTime.flatMap { tracking?.frame(at: $0, strength: strength, cropMargin: viewport.cropMargin) }
                        let transform = viewport.transform(translation: trackingFrame?.translation ?? .zero)
                        let centered = transform.centered(in: size)
                        let region = (dragRegion ?? model.selection ?? trackingFrame?.region).map(transform.visibleRegion)
                        Image(decorative: frame, scale: 1)
                            .resizable()
                            .scaleEffect(viewport.zoom)
                            .offset(x: centered.tx, y: centered.ty)
                            .accessibilityLabel("영상 프레임")

                        if let region {
                            RegionOutline(region: region, size: size, isSelection: model.selection != nil || dragRegion != nil)
                        }
                        if model.canSelect {
                            Color.clear
                                .contentShape(Rectangle())
                                .gesture(selectionGesture(in: size, transform: transform))
                                .accessibilityHidden(true)
                        }
                    } else if model.previewLoading {
                        ProgressView("프레임 읽는 중")
                    } else if let error = model.previewError {
                        ContentUnavailableView("프레임을 열 수 없습니다", systemImage: "exclamationmark.triangle", description: Text(error))
                    }
                }
                .frame(width: size.width, height: size.height)
                .clipped()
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
        .background(.black.opacity(0.72))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(EditorPalette.line).allowsHitTesting(false) }
    }

    private func selectionGesture(in size: CGSize, transform: ViewportTransform) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .updating($dragRegion) { drag, region, _ in
                region = self.region(from: drag, in: size, transform: transform)
            }
            .onEnded {
                model.select(region(from: $0, in: size, transform: transform))
            }
    }

    private func region(from drag: DragGesture.Value, in size: CGSize, transform: ViewportTransform) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        let start = drag.startLocation
        let end = drag.location
        let selection = model.selection
        let startVisible = CGPoint(x: start.x / size.width, y: start.y / size.height)
        let endVisible = CGPoint(x: end.x / size.width, y: end.y / size.height)
        let operation = RegionSelection.drag(at: startVisible, in: selection.map(transform.visibleRegion),
                                             tolerance: CGSize(width: 20 / size.width, height: 20 / size.height))
        if case .draw = operation, hypot(end.x - start.x, end.y - start.y) < 8 {
            let edge = min(size.width, size.height) * 0.13
            let tap = CGRect(x: (start.x - edge / 2) / size.width, y: (start.y - edge / 2) / size.height,
                             width: edge / size.width, height: edge / size.height)
            return transform.sourceRegion(for: tap)
        }
        return RegionSelection.update(operation, region: selection, start: transform.sourcePoint(for: startVisible),
                                      end: transform.sourcePoint(for: endVisible),
                                      minimum: CGSize(width: 8 / (size.width * transform.zoom), height: 8 / (size.height * transform.zoom)))
    }

    private func fittedSize(_ source: CGSize, in available: CGSize) -> CGSize {
        let scale = min(available.width / source.width, available.height / source.height)
        return CGSize(width: source.width * scale, height: source.height * scale)
    }
}

private struct RegionOutline: View {
    let region: CGRect
    let size: CGSize
    let isSelection: Bool

    var body: some View {
        let color = isSelection ? Color.yellow : EditorPalette.accent
        ZStack {
            RoundedRectangle(cornerRadius: 2)
                .stroke(color, lineWidth: 2)
                .frame(width: region.width * size.width, height: region.height * size.height)
                .position(x: region.midX * size.width, y: region.midY * size.height)
            if isSelection {
                let handles = [CGPoint(x: 0, y: 0), CGPoint(x: 0.5, y: 0), CGPoint(x: 1, y: 0),
                               CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5),
                               CGPoint(x: 0, y: 1), CGPoint(x: 0.5, y: 1), CGPoint(x: 1, y: 1)]
                ForEach(handles.indices, id: \.self) { index in
                    let handle = handles[index]
                    Circle().fill(color)
                        .overlay { Circle().strokeBorder(.black.opacity(0.65), lineWidth: 1) }
                        .frame(width: 10, height: 10)
                        .position(x: (region.minX + handle.x * region.width) * size.width,
                                  y: (region.minY + handle.y * region.height) * size.height)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
