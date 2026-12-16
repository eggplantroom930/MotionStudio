import AVFoundation
import Combine
import SwiftUI

struct EditorPlaybackEvents: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var model: EditorModel

    private struct Look: Equatable {
        let zoom: Double
        let edges: StabilizationEdges
        let lock: Double
        let framing: StabilizationFraming
        let cameraEnabled: Bool
        let cameraStrength: Double
        let cinematicEnabled: Bool
        let cinematicZoom: Double
    }

    func body(content: Content) -> some View {
        let look = Look(zoom: model.previewZoom, edges: model.stabilizationEdges, lock: model.effectiveLockStrength,
                        framing: model.framing, cameraEnabled: model.isCameraStabilizationEnabled,
                        cameraStrength: model.cameraStrength, cinematicEnabled: model.isCinematicEnabled,
                        cinematicZoom: model.cinematicZoomLimit)
        content
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { Task { await model.flushProject() } }
            }
            .onChange(of: model.plateCover) { model.refreshPlateCover() }
            .onChange(of: look) { if model.isPlaying { model.refreshPlaybackComposition() } }
            .onChange(of: model.effectiveSpeedStrength) { model.updatePreviewSpeed() }
            .onChange(of: model.speedAnalysisMode) { model.updatePreviewSpeed() }
            .onReceive(Timer.publish(every: 0.08, on: .main, in: .common).autoconnect()) { _ in model.syncPlaybackTime() }
            .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification).receive(on: RunLoop.main)) {
                model.playbackEnded($0)
            }
            .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification).receive(on: RunLoop.main)) {
                model.playbackFailed($0)
            }
    }
}
