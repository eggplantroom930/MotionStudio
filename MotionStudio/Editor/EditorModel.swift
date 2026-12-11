import AVFoundation
import SwiftUI

@MainActor
final class EditorModel: ObservableObject {
    @Published private(set) var clip: VideoClip?
    @Published private(set) var frameIndex = 0
    @Published private(set) var preview: CGImage?
    @Published private(set) var previewLoading = false
    @Published private(set) var previewError: String?
    @Published private(set) var selection: CGRect?
    @Published private(set) var result: TrackingResult?
    @Published private(set) var progress: TrackingProgress?
    @Published private(set) var isImporting = false
    @Published private(set) var isPlaying = false
    @Published var errorMessage: String?
    @Published private(set) var status = "파일 앱에서 영상을 열어 시작하세요."

    let player = AVPlayer()
    private var trackingTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var playbackTask: Task<Void, Never>?

    var isTracking: Bool { progress != nil }
    var canSelect: Bool { preview != nil && !isPlaying && !isTracking && !isImporting }
    var currentTime: CMTime? { clip?.frames.timestamps[frameIndex] }

    var currentSample: TrackSample? {
        guard let samples = result?.samples, let first = samples.first else { return nil }
        let offset = frameIndex - first.frameIndex
        return samples.indices.contains(offset) ? samples[offset] : nil
    }

    var overlayRegion: CGRect? {
        if let selection { return selection }
        guard let bounds = currentSample?.bounds, let clip else { return nil }
        return clip.geometry.displayRect(fromSourcePixels: bounds.rect)
    }

    func importVideo(_ url: URL) async {
        guard !isImporting, !isTracking else { return }
        pause()
        isImporting = true
        defer { isImporting = false }

        do {
            let next = try await MediaImport.open(url)
            let previous = clip?.directory
            previewTask?.cancel()
            player.replaceCurrentItem(with: AVPlayerItem(asset: next.asset))
            clip = next
            frameIndex = 0
            selection = nil
            result = nil
            status = "미리보기에서 피사체를 탭하거나 영역을 드래그하세요."
            loadPreview()
            if let previous { try? FileManager.default.removeItem(at: previous) }
        } catch {
            showError(error)
        }
    }

    func select(_ region: CGRect) {
        guard canSelect, !region.isEmpty else { return }
        selection = region
        status = "선택한 프레임에서 정방향 추적을 시작할 수 있습니다."
    }

    func seek(to index: Int) {
        guard !isImporting, !isTracking, let clip else { return }
        let target = min(max(0, index), clip.frames.timestamps.count - 1)
        if isPlaying {
            stopPlayback()
        } else if target == frameIndex {
            return
        }
        if target != frameIndex { selection = nil }
        frameIndex = target
        loadPreview()
    }

    func togglePlayback() {
        if isPlaying {
            pause()
            return
        }
        guard !isImporting, !isTracking, let clip, let currentTime else { return }
        selection = nil
        let target = frameIndex == clip.frames.timestamps.count - 1 ? clip.frames.timestamps[0] : currentTime
        isPlaying = true
        previewTask?.cancel()
        playbackTask = Task {
            let reached = await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            guard !Task.isCancelled, isPlaying else { return }
            if reached {
                player.play()
                syncPlaybackTime()
            } else {
                pause()
                showError(MediaError.frameUnavailable)
            }
        }
    }

    func syncPlaybackTime() {
        guard isPlaying, player.rate > 0, let clip else { return }
        let time = player.currentTime()
        guard time.isNumeric else { return }
        let index = clip.frames.index(atOrBefore: time)
        if frameIndex != index { frameIndex = index }
    }

    func playbackEnded(_ notification: Notification) {
        guard isPlaying, let item = notification.object as? AVPlayerItem, item === player.currentItem else { return }
        seek(to: (clip?.frames.timestamps.count ?? 1) - 1)
    }

    func pause() {
        guard isPlaying else { return }
        syncPlaybackTime()
        stopPlayback()
        loadPreview()
    }

    private func stopPlayback() {
        playbackTask?.cancel()
        playbackTask = nil
        isPlaying = false
        player.pause()
        player.currentItem?.cancelPendingSeeks()
    }

    private func loadPreview() {
        previewTask?.cancel()
        preview = nil
        previewError = nil
        guard let clip, let currentTime else { return }
        previewLoading = true
        previewTask = Task {
            do {
                let image = try await PreviewFrame.image(in: clip.asset, at: currentTime)
                guard !Task.isCancelled else { return }
                preview = image
            } catch {
                guard !Task.isCancelled else { return }
                previewError = error.localizedDescription
            }
            previewLoading = false
        }
    }

    func beginTracking() {
        guard canSelect, let clip, let selection else { return }
        let start = frameIndex
        progress = TrackingProgress(processed: 0, total: clip.frames.timestamps.count - start)
        status = "선택 영역을 분석하는 중입니다."
        trackingTask = Task {
            defer {
                progress = nil
                trackingTask = nil
            }
            do {
                let next = try await TrackingEngine.track(clip: clip, startFrame: start, displayRegion: selection) {
                    self.progress = $0
                }
                try Task.checkCancellation()
                result = next
                self.selection = nil
                status = next.termination == .targetLost
                    ? "피사체를 놓친 프레임에서 추적을 멈췄습니다."
                    : "영상 끝까지 추적했습니다."
            } catch is CancellationError {
                status = "추적을 취소했습니다."
            } catch {
                status = "추적 오류가 발생했습니다."
                showError(error)
            }
        }
    }

    func cancelTracking() {
        trackingTask?.cancel()
    }

    func showError(_ error: Error) {
        errorMessage = error.localizedDescription
    }
}
