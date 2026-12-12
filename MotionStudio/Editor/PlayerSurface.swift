import AVFoundation
import SwiftUI
import UIKit

struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    let tracking: TrackingPreview?
    let strength: Double
    let viewport: StabilizationViewport

    func makeUIView(context: Context) -> PlayerView {
        PlayerView(frame: .zero)
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        view.configure(player: player, tracking: tracking, strength: strength, viewport: viewport)
    }

    static func dismantleUIView(_ view: PlayerView, coordinator: ()) {
        view.detachPlayer()
    }

    final class PlayerView: UIView {
        private let playerLayer = AVPlayerLayer()
        private let regionLayer = CALayer()
        private var displayLink: CADisplayLink?
        private var tracking: TrackingPreview?
        private var strength = 0.0
        private var viewport = StabilizationViewport(zoom: 1, edges: .black)

        override init(frame: CGRect) {
            super.init(frame: frame)
            clipsToBounds = true
            playerLayer.videoGravity = .resizeAspect
            regionLayer.borderColor = UIColor(EditorPalette.accent).cgColor
            regionLayer.borderWidth = 2
            regionLayer.cornerRadius = 2
            regionLayer.isHidden = true
            layer.addSublayer(playerLayer)
            layer.addSublayer(regionLayer)
        }

        required init?(coder: NSCoder) {
            fatalError("PlayerView is created by PlayerSurface")
        }

        func configure(player: AVPlayer, tracking: TrackingPreview?, strength: Double, viewport: StabilizationViewport) {
            if playerLayer.player !== player { playerLayer.player = player }
            self.tracking = tracking
            self.strength = strength
            self.viewport = viewport
            updateDisplayLink()
            if displayLink == nil { updateTracking() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.bounds = CGRect(origin: .zero, size: bounds.size)
            playerLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
            CATransaction.commit()
            updateTracking()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            updateDisplayLink()
        }

        func detachPlayer() {
            tracking = nil
            updateDisplayLink()
            playerLayer.player = nil
        }

        private func updateDisplayLink() {
            guard window != nil, tracking != nil else {
                displayLink?.invalidate()
                displayLink = nil
                return
            }
            guard displayLink == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(updateTracking))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        @objc private func updateTracking() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }

            let videoRect = playerLayer.videoRect
            let time = playerLayer.player?.currentTime() ?? .invalid
            let frame = videoRect.isEmpty ? nil : tracking?.frame(at: time, strength: strength, cropMargin: viewport.cropMargin)
            let position = viewport.transform(translation: frame?.translation ?? .zero)
            let transform = position.centered(in: videoRect.size)
            if playerLayer.affineTransform() != transform { playerLayer.setAffineTransform(transform) }

            guard let region = frame?.region.map(position.visibleRegion) else {
                regionLayer.isHidden = true
                return
            }
            let box = CGRect(
                x: videoRect.minX + region.minX * videoRect.width,
                y: videoRect.minY + region.minY * videoRect.height,
                width: region.width * videoRect.width,
                height: region.height * videoRect.height
            )
            if regionLayer.frame != box { regionLayer.frame = box }
            if regionLayer.isHidden { regionLayer.isHidden = false }
        }
    }
}
