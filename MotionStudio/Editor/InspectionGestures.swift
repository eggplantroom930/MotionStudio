import SwiftUI

/// Shared camera for the displayed image and its editing handles.
struct InspectionGestures: ViewModifier {
    let size: CGSize
    @Binding var viewport: InspectionViewport
    @Binding var magnifying: Bool
    @Binding var showingOriginal: Bool
    var canCompare: Bool

    @GestureState private var pinch: InspectionViewport?
    @GestureState private var holding = false

    func body(content: Content) -> some View {
        let displayed = pinch ?? viewport
        content
            .scaleEffect(displayed.scale, anchor: .topLeading)
            .offset(x: displayed.offset.x * size.width, y: displayed.offset.y * size.height)
            .frame(width: size.width, height: size.height)
            .clipped()
            .contentShape(Rectangle())
            .simultaneousGesture(
                MagnifyGesture(minimumScaleDelta: 0.015)
                    .updating($pinch) { value, state, _ in
                        state = viewport.magnified(by: value.magnification, at: point(value.startAnchor))
                    }
                    .onEnded { value in
                        viewport = viewport.magnified(by: value.magnification, at: point(value.startAnchor))
                    }
            )
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.38, maximumDistance: 8)
                    .sequenced(before: DragGesture(minimumDistance: 0))
                    .updating($holding) { value, state, _ in
                        if case .second(true, _) = value { state = true }
                    },
                including: canCompare ? .all : .none
            )
            .onChange(of: pinch != nil) { _, value in magnifying = value }
            .onChange(of: holding) { _, value in showingOriginal = value && canCompare }
            .onChange(of: canCompare) { _, value in if !value { showingOriginal = false } }
            .onDisappear {
                magnifying = false
                showingOriginal = false
            }
    }

    private func point(_ anchor: UnitPoint) -> CGPoint {
        CGPoint(x: anchor.x, y: anchor.y)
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
