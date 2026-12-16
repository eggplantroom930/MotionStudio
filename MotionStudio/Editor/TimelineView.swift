import SwiftUI

@MainActor
struct TimelineView: View {
    @ObservedObject var model: EditorModel
    var sequenceWorkspace = false
    @State private var showingTrim = false

    var body: some View {
        let frameCount = model.clip?.frames.timestamps.count ?? 0
        let range = model.editableFrames
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button { model.seek(to: model.keptFrames.lowerBound) } label: {
                    Label("첫 프레임", systemImage: "backward.end").labelStyle(.iconOnly)
                }
                Button { model.stepFrame(by: -1) } label: {
                    Label("이전 프레임", systemImage: "backward.frame").labelStyle(.iconOnly)
                }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(!model.canStepFrame(by: -1))

                Button(action: { model.toggleTransport(sequence: sequenceWorkspace) }) {
                    let playing = model.transportPlaying
                    Label(playing ? "일시 정지" : "재생", systemImage: playing ? "pause.fill" : "play.fill")
                    .labelStyle(.iconOnly)
                }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(!model.canToggleTransport || model.isEnteringTimelineText)

                Button { model.stepFrame(by: 1) } label: {
                    Label("다음 프레임", systemImage: "forward.frame").labelStyle(.iconOnly)
                }
                .keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(!model.canStepFrame(by: 1))
                Button { model.seek(to: model.keptFrames.upperBound) } label: {
                    Label("마지막 프레임", systemImage: "forward.end").labelStyle(.iconOnly)
                }

                if model.hasTimelineSelection {
                    Button(action: model.toggleSpeedPreview) {
                        Image(systemName: model.speedPreviewEnabled ? "gauge.with.dots.needle.67percent" : "gauge.with.dots.needle.33percent")
                            .foregroundStyle(model.speedPreviewEnabled ? EditorPalette.accent : Color.secondary)
                    }
                    .accessibilityLabel(model.speedPreviewEnabled ? "접근 속도 보정 끄기" : "접근 속도 보정 켜기")
                    .accessibilityValue("\(model.currentPreviewSpeed.formatted(.number.precision(.fractionLength(2))))배")
                    .disabled(model.isBusy)
                }

                Button { showingTrim.toggle() } label: {
                    Label("자르기", systemImage: "scissors").labelStyle(.iconOnly)
                        .foregroundStyle(showingTrim || model.trim != nil ? EditorPalette.accent : Color.secondary)
                }
                if !sequenceWorkspace {
                    Button("현재 프레임 앞에서 컷 나누기", systemImage: "rectangle.split.2x1", action: model.splitAtPlayhead)
                        .labelStyle(.iconOnly).keyboardShortcut("s", modifiers: []).disabled(!model.canSplitAtPlayhead)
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
            .disabled(model.isEnteringTimelineText)

            if !model.cuts.isEmpty && !sequenceWorkspace { cutStrip }
            if showingTrim { TrimControls(model: model).id(model.activeCutID) }

            Slider(value: Binding(
                get: { Double(model.frameIndex) },
                set: { model.seek(to: Int($0)) }
            ), in: Double(range.lowerBound)...Double(max(range.lowerBound + 1, range.upperBound)), step: 1)
            .disabled(range.count <= 1)
            .accessibilityLabel("프레임 탐색")
            .accessibilityValue("\(frameCount == 0 ? 0 : model.frameIndex + 1) / \(frameCount)")

            if model.trim != nil, !showingTrim {
                let kept = model.keptFrames
                coverage(start: kept.lowerBound, end: kept.upperBound, within: range, lost: false, color: .yellow)
                    .accessibilityLabel("남길 구간 \(kept.lowerBound + 1)–\(kept.upperBound + 1) 프레임")
            }

            if let mask = model.selectedPrivacyMask {
                PrivacyTimelineRibbon(mask: mask, range: model.keptFrames, seek: model.seek(to:))
            }

            if let result = model.result, let first = result.samples.first, let last = result.samples.last {
                coverage(start: first.frameIndex, end: last.frameIndex, within: range, lost: last.state == .lost)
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

    private var cutStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 7) {
                    ForEach(Array(model.cuts.enumerated()), id: \.element.id) { index, cut in
                        let selected = cut.id == model.activeCutID
                        let first = selected ? model.keptFrames.lowerBound : cut.trim.first
                        let last = selected ? model.keptFrames.upperBound : cut.trim.last
                        Button { model.selectCut(cut.id) } label: {
                            HStack(spacing: 6) {
                                Text(cut.displayName(fallback: "컷 \(index + 1)")).fontWeight(.semibold)
                                Text("\(first + 1)–\(last + 1)").monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 3)
                        }
                        .buttonStyle(.bordered)
                        .tint(selected ? EditorPalette.accent : Color.secondary)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .id(cut.id)
                    }
                }
                .font(.footnote)
            }
            .scrollIndicators(.hidden)
            .onChange(of: model.activeCutID, initial: true) { _, id in
                if let id { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private func coverage(start: Int, end: Int, within frames: ClosedRange<Int>, lost: Bool, color: Color = EditorPalette.accent) -> some View {
        GeometryReader { geometry in
            let range = CGFloat(max(1, frames.upperBound - frames.lowerBound))
            let width = max(0, geometry.size.width - 4)
            let startX = width * CGFloat(max(0, start - frames.lowerBound)) / range
            let endX = width * CGFloat(min(frames.upperBound, end) - frames.lowerBound) / range
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.12))
                Capsule().fill(color)
                    .frame(width: max(4, endX - startX + 4)).offset(x: startX)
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

private struct PrivacyTimelineRibbon: View {
    let mask: PrivacyMask
    let range: ClosedRange<Int>
    let seek: (Int) -> Void

    var body: some View {
        HStack(spacing: 7) {
            Text(mask.name).lineLimit(1).frame(maxWidth: 100, alignment: .leading)
            Canvas { context, size in
                var coverage = Path()
                coverage.addRect(CGRect(origin: .zero, size: size))
                context.fill(coverage, with: .color(.gray.opacity(0.32)))
                let columns = max(1, min(800, Int(size.width)))
                let width = size.width / CGFloat(columns)
                for column in 0..<columns {
                    let start = range.lowerBound + (column * range.count) / columns
                    let end = min(range.upperBound, range.lowerBound + max(0, ((column + 1) * range.count) / columns - 1))
                    let candidates = start...max(start, end)
                    let status = ribbonState(candidates)
                    guard let status else { continue }
                    let color: Color
                    switch status {
                    case .lost: color = .red
                    case .uncertain: color = .orange
                    case .manual: color = .yellow
                    case .detected, .tracked: color = .mint
                    }
                    let rectangle = CGRect(x: CGFloat(column) * width, y: 0, width: max(1, width), height: size.height)
                    context.fill(Path(rectangle), with: .color(color))
                }
            }
            .frame(height: 6)
            .clipShape(.capsule)
            .accessibilityLabel("가림 타임라인")
            .accessibilityHint("초록은 추적, 주황은 낮은 신뢰도, 빨강은 실패, 노랑은 수동, 회색은 미분석")
            .overlay {
                GeometryReader { geometry in
                    Color.clear.contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onEnded { drag in
                            let fraction = min(1, max(0, drag.location.x / max(1, geometry.size.width)))
                            seek(range.lowerBound + Int((fraction * CGFloat(range.count - 1)).rounded()))
                        })
                }
            }
        }
        .font(.caption2)
    }

    private func ribbonState(_ range: ClosedRange<Int>) -> PrivacySample.State? {
        // Sample a bounded number of frames per screen pixel on long clips.
        let step = max(1, range.count / 6)
        let samples = stride(from: range.lowerBound, through: range.upperBound, by: step).compactMap { mask.sample(at: $0)?.state }
        for state in [PrivacySample.State.lost, .uncertain, .manual, .tracked, .detected] where samples.contains(state) {
            return state
        }
        return nil
    }
}
