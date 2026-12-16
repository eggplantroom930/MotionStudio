import AVFoundation
import SwiftUI
import UIKit

struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    let tracking: TrackingPreview?
    let strength: Double
    let viewport: StabilizationViewport
    let compositesViewport: Bool
    let framing: StabilizationFraming
    let cameraMotion: CameraStabilization?
    let cameraStrength: Double
    let cinematicPlan: CinematicPlan?
    let cinematicZoomLimit: CGFloat
    var showOutlines = true
    var showAnchor = false

    func makeUIView(context: Context) -> PlayerView {
        PlayerView(frame: .zero)
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        view.configure(player: player, tracking: tracking, strength: strength, viewport: viewport,
                       compositesViewport: compositesViewport, framing: framing, cameraMotion: cameraMotion,
                       cameraStrength: cameraStrength, cinematicPlan: cinematicPlan, cinematicZoomLimit: cinematicZoomLimit,
                       showOutlines: showOutlines, showAnchor: showAnchor)
    }

    static func dismantleUIView(_ view: PlayerView, coordinator: ()) {
        view.detachPlayer()
    }

    final class PlayerView: UIView {
        private let playerLayer = AVPlayerLayer()
        private let regionLayer = CAShapeLayer()
        private let anchorLayer = CAShapeLayer()
        private var displayLink: CADisplayLink?
        private var tracking: TrackingPreview?
        private var strength = 0.0
        private var viewport = StabilizationViewport(zoom: 1, edges: .black)
        private var compositesViewport = false
        private var framing = StabilizationFraming()
        private var cameraMotion: CameraStabilization?
        private var cameraStrength = 1.0
        private var cinematicPlan: CinematicPlan?
        private var showsOutlines = true
        private var showsAnchor = false
        private var cinematicZoomLimit: CGFloat = CinematicPlan.defaultLimit

        override init(frame: CGRect) {
            super.init(frame: frame)
            clipsToBounds = true
            playerLayer.videoGravity = .resizeAspect
            regionLayer.strokeColor = UIColor(EditorPalette.accent).cgColor
            regionLayer.fillColor = nil
            regionLayer.lineWidth = 2
            regionLayer.lineJoin = .round
            regionLayer.isHidden = true
            layer.addSublayer(playerLayer)
            layer.addSublayer(regionLayer)
            anchorLayer.fillColor = nil
            anchorLayer.strokeColor = UIColor.yellow.cgColor
            anchorLayer.isHidden = true
            layer.addSublayer(anchorLayer)
        }

        required init?(coder: NSCoder) {
            fatalError("PlayerView is created by PlayerSurface")
        }

        func configure(player: AVPlayer, tracking: TrackingPreview?, strength: Double, viewport: StabilizationViewport,
                       compositesViewport: Bool, framing: StabilizationFraming, cameraMotion: CameraStabilization?,
                       cameraStrength: Double, cinematicPlan: CinematicPlan?, cinematicZoomLimit: CGFloat,
                       showOutlines: Bool, showAnchor: Bool) {
            if playerLayer.player !== player { playerLayer.player = player }
            self.tracking = tracking
            self.strength = strength
            self.viewport = viewport
            self.compositesViewport = compositesViewport
            self.framing = framing
            self.cameraMotion = cameraMotion
            self.cameraStrength = cameraStrength
            self.cinematicPlan = cinematicPlan
            self.cinematicZoomLimit = cinematicZoomLimit
            showsOutlines = showOutlines
            showsAnchor = showAnchor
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
            anchorLayer.frame = bounds
            CATransaction.commit()
            updateTracking()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            updateDisplayLink()
        }

        func detachPlayer() {
            tracking = nil
            cameraMotion = nil
            cinematicPlan = nil
            updateDisplayLink()
            playerLayer.player = nil
        }

        private func updateDisplayLink() {
            guard window != nil, tracking != nil || cameraMotion != nil || cinematicPlan != nil else {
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
            let frame = videoRect.isEmpty ? nil : tracking?.frame(at: time, strength: strength, cropMargin: viewport.cropMargin,
                                                                 framing: framing, zoom: viewport.zoom)
            let translation = cameraMotion?.translation(at: time, strength: cameraStrength, margin: viewport.cropMargin,
                                                        framing: framing) ?? frame?.translation ?? .zero
            let position = cinematicPlan?.transform(at: time, zoomLimit: cinematicZoomLimit) ?? viewport.transform(translation: translation)
            let transform = compositesViewport ? CGAffineTransform.identity : position.centered(in: videoRect.size)
            if playerLayer.affineTransform() != transform { playerLayer.setAffineTransform(transform) }
            if showsAnchor, showsOutlines, let subject = frame?.subjectPoint {
                let point = position.visiblePoint(for: subject)
                let center = CGPoint(x: videoRect.minX + point.x * videoRect.width, y: videoRect.minY + point.y * videoRect.height)
                let radius = 7 * position.zoom
                let circle = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                let path = CGMutablePath()
                path.addEllipse(in: circle)
                path.move(to: CGPoint(x: center.x - radius * 1.4, y: center.y))
                path.addLine(to: CGPoint(x: center.x + radius * 1.4, y: center.y))
                path.move(to: CGPoint(x: center.x, y: center.y - radius * 1.4))
                path.addLine(to: CGPoint(x: center.x, y: center.y + radius * 1.4))
                anchorLayer.lineWidth = 1.5 * position.zoom
                anchorLayer.path = path
                anchorLayer.isHidden = false
            } else {
                anchorLayer.isHidden = true
            }

            guard showsOutlines, let region = frame?.region.map(position.visibleRegion) else {
                regionLayer.isHidden = true
                return
            }
            let box = CGRect(
                x: videoRect.minX + region.minX * videoRect.width,
                y: videoRect.minY + region.minY * videoRect.height,
                width: region.width * videoRect.width,
                height: region.height * videoRect.height
            )
            if let outline = frame?.outline {
                let path = CGMutablePath()
                path.addLines(between: outline.map { point in
                    let visible = position.visiblePoint(for: point)
                    return CGPoint(x: videoRect.minX + visible.x * videoRect.width,
                                   y: videoRect.minY + visible.y * videoRect.height)
                })
                path.closeSubpath()
                regionLayer.path = path
            } else {
                regionLayer.path = CGPath(roundedRect: box, cornerWidth: 2, cornerHeight: 2, transform: nil)
            }
            if regionLayer.isHidden { regionLayer.isHidden = false }
        }
    }
}
