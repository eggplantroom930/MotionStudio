import AVFoundation
import SwiftUI
import UIKit

struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    let frames: FrameIndex
    let tracking: TrackingPreview?
    let strength: Double

    func makeUIView(context: Context) -> PlayerView {
        PlayerView(frame: .zero)
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        view.configure(player: player, frames: frames, tracking: tracking, strength: strength)
    }

    static func dismantleUIView(_ view: PlayerView, coordinator: ()) {
        view.detachPlayer()
    }

    final class PlayerView: UIView {
        private let playerLayer = AVPlayerLayer()
        private let regionLayer = CAShapeLayer()
        private var displayLink: CADisplayLink?
        private var frames: FrameIndex?
        private var tracking: TrackingPreview?
        private var strength = 0.0

        override init(frame: CGRect) {
            super.init(frame: frame)
            clipsToBounds = true
            playerLayer.videoGravity = .resizeAspect
            regionLayer.strokeColor = UIColor(EditorPalette.accent).cgColor
            regionLayer.fillColor = nil
            regionLayer.lineWidth = 2
            layer.addSublayer(playerLayer)
            layer.addSublayer(regionLayer)
        }

        required init?(coder: NSCoder) {
            fatalError("PlayerView is created by PlayerSurface")
        }

        func configure(player: AVPlayer, frames: FrameIndex, tracking: TrackingPreview?, strength: Double) {
            if playerLayer.player !== player { playerLayer.player = player }
            self.frames = frames
            self.tracking = tracking
            self.strength = strength
            updateDisplayLink()
            updateTracking()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.bounds = CGRect(origin: .zero, size: bounds.size)
            playerLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
            regionLayer.frame = bounds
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
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        @objc private func updateTracking() {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }

            let videoRect = playerLayer.videoRect
            guard let frames, let time = playerLayer.player?.currentTime(), time.isNumeric,
                  let frame = tracking?.frame(at: frames.index(atOrBefore: time), strength: strength),
                  !videoRect.isEmpty else {
                playerLayer.setAffineTransform(.identity)
                regionLayer.path = nil
                return
            }

            playerLayer.setAffineTransform(CGAffineTransform(
                translationX: frame.translation.dx * videoRect.width,
                y: frame.translation.dy * videoRect.height
            ))
            let box = CGRect(
                x: videoRect.minX + frame.region.minX * videoRect.width,
                y: videoRect.minY + frame.region.minY * videoRect.height,
                width: frame.region.width * videoRect.width,
                height: frame.region.height * videoRect.height
            )
            regionLayer.path = CGPath(roundedRect: box, cornerWidth: 2, cornerHeight: 2, transform: nil)
        }
    }
}
