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
                let zoom = CGFloat(model.previewZoom)
                ZStack {
                    if model.isPlaying {
                        PlayerSurface(player: model.player, tracking: tracking, strength: strength, zoom: zoom)
                    } else if let frame = model.preview {
                        let trackingFrame = model.currentTime.flatMap { tracking?.frame(at: $0, strength: strength) }
                        let transform = ViewportTransform(translation: trackingFrame?.translation ?? .zero, zoom: zoom)
                        let centered = transform.centered(in: size)
                        let region = (model.selection ?? trackingFrame?.region).map(transform.visibleRegion)
                        Image(decorative: frame, scale: 1)
                            .resizable()
                            .scaleEffect(zoom)
                            .offset(x: centered.tx, y: centered.ty)
                            .accessibilityLabel("영상 프레임")

                        if let region = dragRegion ?? region {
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
                region = self.region(from: drag, in: size)
            }
            .onEnded {
                let visible = region(from: $0, in: size)
                model.select(transform.sourceRegion(for: visible))
            }
    }

    private func region(from drag: DragGesture.Value, in size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        let start = drag.startLocation
        let end = drag.location
        let frame = CGRect(origin: .zero, size: size)
        let rect: CGRect
        if abs(end.x - start.x) < 12 || abs(end.y - start.y) < 12 {
            let edge = min(size.width, size.height) * 0.16
            rect = CGRect(x: start.x - edge / 2, y: start.y - edge / 2, width: edge, height: edge)
        } else {
            rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                          width: abs(end.x - start.x), height: abs(end.y - start.y))
        }
        return rect.intersection(frame).applying(CGAffineTransform(scaleX: 1 / size.width, y: 1 / size.height))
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
        RoundedRectangle(cornerRadius: 2)
            .stroke(isSelection ? Color.yellow : EditorPalette.accent, lineWidth: 2)
            .frame(width: region.width * size.width, height: region.height * size.height)
            .position(x: region.midX * size.width, y: region.midY * size.height)
            .accessibilityHidden(true)
    }
}
