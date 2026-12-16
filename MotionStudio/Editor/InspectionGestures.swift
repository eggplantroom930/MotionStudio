import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Shared camera for the displayed image and its editing handles.
struct InspectionGestures: ViewModifier {
    let size: CGSize
    @Binding var viewport: InspectionViewport
    @Binding var magnifying: Bool
    @Binding var showingOriginal: Bool
    var canCompare: Bool

    @State private var gestureStart: InspectionViewport?
    @GestureState private var holding = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(viewport.scale, anchor: .topLeading)
            .offset(x: viewport.offset.x * size.width, y: viewport.offset.y * size.height)
            .frame(width: size.width, height: size.height)
            .clipped()
            .contentShape(Rectangle())
            .background {
                InspectionTouchSurface { state, scale, start, center in
                    if state == .began {
                        gestureStart = viewport
                        magnifying = true
                        showingOriginal = false
                    }
                    if state == .changed || state == .ended, let gestureStart {
                        viewport = gestureStart.transformed(by: scale, from: start, to: center)
                    }
                    if state == .ended || state == .cancelled || state == .failed {
                        gestureStart = nil
                        magnifying = false
                    }
                }
                .accessibilityHidden(true)
            }
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.38, maximumDistance: 8)
                    .sequenced(before: DragGesture(minimumDistance: 0))
                    .updating($holding) { value, state, _ in
                        if case .second(true, _) = value { state = true }
                    },
                including: canCompare ? .all : .none
            )
            .onChange(of: holding) { _, value in showingOriginal = value && canCompare && !magnifying }
            .onChange(of: canCompare) { _, value in if !value { showingOriginal = false } }
            .onDisappear {
                magnifying = false
                showingOriginal = false
            }
    }

}

/// Attaches to the window so the surface observes two fingers without intercepting editing handles.
private struct InspectionTouchSurface: UIViewRepresentable {
    typealias Change = (UIGestureRecognizer.State, CGFloat, CGPoint, CGPoint) -> Void
    let change: Change

    func makeUIView(context: Context) -> Surface { Surface() }
    func updateUIView(_ view: Surface, context: Context) { view.change = change }
    static func dismantleUIView(_ view: Surface, coordinator: ()) { view.detach() }

    final class Surface: UIView, UIGestureRecognizerDelegate {
        private let gesture = TwoFingerGesture()
        private weak var attachedWindow: UIWindow?
        var change: Change?

        override init(frame: CGRect = .zero) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            gesture.delegate = self
            gesture.cancelsTouchesInView = false
            gesture.delaysTouchesEnded = false
            gesture.addTarget(self, action: #selector(handle))
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            window?.addGestureRecognizer(gesture)
            attachedWindow = window
        }

        func detach() {
            attachedWindow?.removeGestureRecognizer(gesture)
            attachedWindow = nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard touch.type == .direct, let attachedWindow, bounds.width > 0, bounds.height > 0 else { return false }
            return convert(bounds, to: attachedWindow).contains(touch.location(in: attachedWindow))
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

        @objc private func handle() {
            func normalized(_ point: CGPoint) -> CGPoint {
                let local = convert(point, from: attachedWindow)
                return CGPoint(x: local.x / max(1, bounds.width), y: local.y / max(1, bounds.height))
            }
            change?(gesture.state, gesture.scale, normalized(gesture.start), normalized(gesture.center))
        }
    }

    final class TwoFingerGesture: UIGestureRecognizer {
        private var fingers: Set<UITouch> = []
        private var initialDistance: CGFloat = 1
        private(set) var start = CGPoint.zero
        private(set) var center = CGPoint.zero
        private(set) var scale: CGFloat = 1

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            fingers.formUnion(touches)
            if fingers.count > 2 { state = state == .possible ? .failed : .cancelled; return }
            guard fingers.count == 2, let distance = measure() else { return }
            start = center
            initialDistance = max(1, distance)
            state = .began
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard state == .began || state == .changed, let distance = measure() else { return }
            scale = distance / initialDistance
            state = .changed
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            if state == .began || state == .changed {
                state = .ended
            } else { state = .failed }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            state = state == .possible ? .failed : .cancelled
        }

        override func reset() {
            super.reset()
            fingers.removeAll()
            scale = 1
        }

        private func measure() -> CGFloat? {
            guard fingers.count == 2, let window = view else { return nil }
            let locations = fingers.map { $0.location(in: window) }
            center = CGPoint(x: (locations[0].x + locations[1].x) / 2, y: (locations[0].y + locations[1].y) / 2)
            return hypot(locations[0].x - locations[1].x, locations[0].y - locations[1].y)
        }
    }
}

struct InspectionButtons: View {
    @Binding var clean: Bool
    @Binding var viewport: InspectionViewport
    @Binding var keyboardOriginal: Bool

    var body: some View {
        HStack(spacing: 5) {
            Button {
                keyboardOriginal.toggle()
            } label: {
                Label("원본 비교", systemImage: "rectangle.on.rectangle")
                    .foregroundStyle(keyboardOriginal ? EditorPalette.accent : .white)
            }
            .accessibilityAddTraits(keyboardOriginal ? .isSelected : [])

            Button {
                clean.toggle()
                keyboardOriginal = false
            } label: {
                Label(clean ? "편집 가이드 표시" : "결과만 보기", systemImage: clean ? "viewfinder" : "eye")
                    .foregroundStyle(clean ? EditorPalette.accent : .white)
            }
            .accessibilityAddTraits(clean ? .isSelected : [])

            if viewport.scale > 1 {
                Button {
                    viewport = InspectionViewport()
                } label: {
                    Label("미리보기 확대 초기화", systemImage: "arrow.down.right.and.arrow.up.left")
                }
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.bordered)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .padding(8)
    }
}
