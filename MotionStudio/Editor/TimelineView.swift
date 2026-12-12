import SwiftUI

@MainActor
struct TimelineView: View {
    @ObservedObject var model: EditorModel
    @State private var showingTrim = false

    var body: some View {
        let frameCount = model.clip?.frames.timestamps.count ?? 0
        let lastFrame = max(0, frameCount - 1)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button { model.seek(to: model.frameIndex - 1) } label: {
                    Label("이전 프레임", systemImage: "backward.frame").labelStyle(.iconOnly)
                }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(model.frameIndex == 0)

                Button(action: model.togglePlayback) {
                    Label(model.isPlaying ? "일시 정지" : "재생",
                          systemImage: model.isPlaying ? "pause.fill" : "play.fill")
                    .labelStyle(.iconOnly)
                }
                .keyboardShortcut(.space, modifiers: [])

                Button { model.seek(to: model.frameIndex + 1) } label: {
                    Label("다음 프레임", systemImage: "forward.frame").labelStyle(.iconOnly)
                }
                .keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(model.frameIndex >= lastFrame)

                if model.trackingPreview?.canBalanceApproach == true {
                    Button {
                        model.isApproachBalanceEnabled.toggle()
                    } label: {
                        Image(systemName: model.isApproachBalanceEnabled ? "gauge.with.dots.needle.67percent" : "gauge.with.dots.needle.33percent")
                            .foregroundStyle(model.isApproachBalanceEnabled ? EditorPalette.accent : Color.secondary)
                    }
                    .accessibilityLabel(model.isApproachBalanceEnabled ? "접근 속도 보정 끄기" : "접근 속도 보정 켜기")
                    .accessibilityValue("\(model.currentPreviewSpeed.formatted(.number.precision(.fractionLength(2))))배")
                }

                Button { showingTrim.toggle() } label: {
                    Label("자르기", systemImage: "scissors").labelStyle(.iconOnly)
                        .foregroundStyle(showingTrim || model.trim != nil ? EditorPalette.accent : Color.secondary)
                }

                Spacer(minLength: 4)
                if let time = model.currentTime {
                    Text("\(time.seconds.formatted(.number.precision(.fractionLength(3))))초")
                        .accessibilityLabel("현재 시간")
                    Text("\(model.frameIndex + 1) / \(frameCount)")
                        .accessibilityLabel("현재 프레임 \(model.frameIndex + 1), 총 \(frameCount)")
                } else {
                    Text("타임라인").foregroundStyle(.secondary)
                }
            }
            .font(.subheadline.monospacedDigit())
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: 8))

            if showingTrim { trimControls }

            Slider(value: Binding(
                get: { Double(model.frameIndex) },
                set: { model.seek(to: Int($0)) }
            ), in: 0...Double(max(1, lastFrame)), step: 1)
            .disabled(frameCount <= 1)
            .accessibilityLabel("프레임 탐색")
            .accessibilityValue("\(frameCount == 0 ? 0 : model.frameIndex + 1) / \(frameCount)")

            if model.trim != nil {
                let kept = model.keptFrames
                coverage(start: kept.lowerBound, end: kept.upperBound, lastFrame: lastFrame, lost: false, color: .yellow)
                    .accessibilityLabel("남길 구간 \(kept.lowerBound + 1)–\(kept.upperBound + 1) 프레임")
            }

            if let result = model.result, let first = result.samples.first, let last = result.samples.last {
                coverage(start: first.frameIndex, end: last.frameIndex, lastFrame: lastFrame, lost: last.state == .lost)
                    .accessibilityLabel(last.state == .lost
                        ? "프레임 \(last.frameIndex + 1)에서 피사체 놓침"
                        : "프레임 \(first.frameIndex + 1)부터 \(last.frameIndex + 1)까지 추적")
            }
        }
        .disabled(model.clip == nil || model.isBusy)
        .padding(12)
        .background(EditorPalette.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(EditorPalette.line).allowsHitTesting(false) }
    }

    private var trimControls: some View {
        let range = model.keptFrames
        return HStack(spacing: 8) {
            Button("현재 프레임부터", systemImage: "bracket.opening") { model.trimAtPlayhead(start: true) }
                .keyboardShortcut("i", modifiers: [])
                .disabled(model.frameIndex > range.upperBound)
            Button("현재 프레임까지", systemImage: "bracket.closing") { model.trimAtPlayhead(start: false) }
                .keyboardShortcut("o", modifiers: [])
                .disabled(model.frameIndex < range.lowerBound)
            Spacer(minLength: 4)
            if let duration = model.keptDuration, duration.isNumeric {
                Text("\(duration.seconds.formatted(.number.precision(.fractionLength(2))))초")
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            Button("초기화", systemImage: "arrow.counterclockwise") { model.clearTrim() }
                .labelStyle(.iconOnly).disabled(model.trim == nil)
        }
        .font(.caption)
        .buttonStyle(.bordered)
    }

    private func coverage(start: Int, end: Int, lastFrame: Int, lost: Bool, color: Color = EditorPalette.accent) -> some View {
        GeometryReader { geometry in
            let range = CGFloat(max(1, lastFrame))
            let width = max(0, geometry.size.width - 4)
            let startX = width * CGFloat(start) / range
            let endX = width * CGFloat(end) / range
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.12))
                Capsule().fill(color)
                    .frame(width: endX - startX + 4).offset(x: startX)
                if lost {
                    Circle().fill(.red).frame(width: 6, height: 6)
                        .offset(x: min(endX, geometry.size.width - 6))
                }
            }
        }
        .frame(height: 4)
        .padding(.horizontal, 10)
    }
}
