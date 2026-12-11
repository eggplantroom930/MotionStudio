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
    @Published private(set) var trackingPreview: TrackingPreview?
    @Published private(set) var progress: TrackingProgress?
    @Published private(set) var isImporting = false
    @Published private(set) var isPlaying = false
    @Published var isSubjectLockEnabled = true
    @Published var subjectLockStrength = 1.0
    @Published var isApproachBalanceEnabled = false
    @Published var approachBalanceStrength = 1.0
    @Published var previewZoom = 1.0
    @Published private(set) var playbackRate: Float = 1
    @Published var errorMessage: String?
    @Published private(set) var status = "영상을 열어 시작하세요."

    let player = AVPlayer()
    private var trackingTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var playbackTask: Task<Void, Never>?

    var isTracking: Bool { progress != nil }
    var canSelect: Bool { preview != nil && !isPlaying && !isTracking && !isImporting }
    var currentTime: CMTime? { clip?.frames.timestamps[frameIndex] }

    var currentSample: TrackSample? { result?.sample(at: frameIndex) }
    var effectiveLockStrength: Double { isSubjectLockEnabled ? subjectLockStrength : 0 }

    func importVideo(_ load: () async throws -> VideoClip) async {
        guard !isImporting, !isTracking else { return }
        pause()
        isImporting = true
        defer { isImporting = false }

        do {
            let next = try await load()
            try Task.checkCancellation()
            previewTask?.cancel()
            let item = AVPlayerItem(asset: next.asset)
            item.audioTimePitchAlgorithm = .timeDomain
            player.replaceCurrentItem(with: item)
            clip = next
            frameIndex = 0
            selection = nil
            result = nil
            trackingPreview = nil
            previewZoom = 1
            status = "미리보기에서 피사체를 탭하거나 영역을 드래그하세요."
            loadPreview()
        } catch is CancellationError {
            return
        } catch {
            showError(error)
        }
    }

    func select(_ region: CGRect) {
        guard canSelect, !region.isEmpty else { return }
        selection = region
        status = "선택한 프레임에서 정방향 추적을 시작할 수 있습니다."
    }

    func adjustSelection(_ component: SelectionComponent, value: Double) {
        guard canSelect, let selection else { return }
        self.selection = component.setting(CGFloat(value), in: selection)
    }

    func editTrackedRegion() {
        guard canSelect, let clip, let result else { return }
        let sample = currentSample?.bounds != nil ? currentSample : result.samples.first
        guard let sample, let bounds = sample.bounds else { return }
        seek(to: sample.frameIndex)
        selection = clip.geometry.displayRect(fromSourcePixels: bounds.rect).intersection(ViewportTransform.bounds)
        status = "영역을 조정한 뒤 정방향 추적을 다시 시작하세요."
    }

    func resetSubject() {
        guard !isImporting, !isTracking, clip != nil else { return }
        pause()
        selection = nil
        result = nil
        trackingPreview = nil
        status = "피사체를 초기화했습니다. 새 영역을 선택하세요."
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
                let rate = approachRate(at: target)
                player.defaultRate = rate
                player.play()
                playbackRate = rate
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
        if player.timeControlStatus == .playing {
            let target = approachRate(at: time)
            let delta = target - player.rate
            if abs(delta) > 0.01 {
                // Ramp the rate in small steps to protect smooth video and audio playback.
                player.rate += min(0.12, max(-0.12, delta))
            }
            if playbackRate != player.rate { playbackRate = player.rate }
        }
    }

    private func approachRate(at time: CMTime) -> Float {
        guard isApproachBalanceEnabled else { return 1 }
        return trackingPreview?.playbackRate(at: time, strength: approachBalanceStrength) ?? 1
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
        playbackRate = 1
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
                let motion = try await TrackingPreview.prepare(result: next, geometry: clip.geometry)
                try Task.checkCancellation()
                result = next
                trackingPreview = motion
                self.selection = nil
                if next.samples.count == 1 {
                    status = "선택한 시점 이후에 추적할 프레임이 없습니다."
                } else if !next.hasTrackedFrames {
                    status = "다음 프레임에서 피사체를 추적하지 못했습니다. 시작 프레임 또는 영역을 바꿔 보세요."
                } else if next.termination == .targetLost {
                    status = "피사체를 놓친 지점까지 추적했습니다. 재생해서 결과를 확인하세요."
                } else {
                    status = "추적을 완료했습니다. 재생해서 결과를 확인하세요."
                }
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
