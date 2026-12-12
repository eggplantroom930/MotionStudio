import AVKit
import SwiftUI
import UIKit

struct ProjectThumbnail: View {
    let project: RecentProject
    var size = CGSize(width: 108, height: 62)
    @State private var thumbnail: CGImage?

    var body: some View {
        Group {
            if let thumbnail {
                Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
            } else {
                Rectangle().fill(EditorPalette.surface).overlay { Image(systemName: "film").foregroundStyle(.secondary) }
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
        .task(id: project.id) {
            guard thumbnail == nil, let url = try? await ProjectStore.shared.previewMedia(id: project.id) else { return }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 320, height: 320)
            if let image = try? await generator.image(at: .zero).image, !Task.isCancelled { thumbnail = image }
        }
    }
}

struct ProjectPreview: View {
    let project: RecentProject
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let player { VideoPlayer(player: player) }
                else if let error { ContentUnavailableView("미리보기 오류", systemImage: "film", description: Text(error)) }
                else { ProgressView() }
            }
            .navigationTitle("\(project.name) · 원본 미리보기")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("닫기") { dismiss() } }
            .task { await open() }
            .onDisappear { player?.pause() }
        }
    }

    private func open() async {
        do {
            let url = try await ProjectStore.shared.previewMedia(id: project.id)
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw MediaError.noVideo }
            let composition = AVMutableVideoComposition(asset: asset) { request in
                request.finish(with: request.sourceImage, context: nil)
            }
            let width = max(composition.renderSize.width, composition.renderSize.height)
            composition.renderScale = Float(min(1, 640 / max(1, width)))
            composition.sourceTrackIDForFrameTiming = track.trackID
            let item = AVPlayerItem(asset: asset)
            item.videoComposition = composition
            try Task.checkCancellation()
            player = AVPlayer(playerItem: item)
        } catch is CancellationError {
            return
        } catch { self.error = error.localizedDescription }
    }
}
