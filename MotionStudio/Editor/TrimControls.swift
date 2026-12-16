import CoreMedia
import SwiftUI

@MainActor
struct TrimControls: View {
    @ObservedObject var model: EditorModel
    @State private var entering: ClipTrim.Boundary?
    @State private var frameEntry = ""
    @GestureState private var dragged: DraggedBoundary?

    private struct DraggedBoundary {
        let boundary: ClipTrim.Boundary
        let frame: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("남길 구간").font(.subheadline.weight(.semibold))
                if let duration = model.keptDuration, duration.isNumeric {
                    Text("\(model.keptFrames.count)프레임 · \(seconds(duration.seconds))")
                        .foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer(minLength: 4)
                Button(model.transportPlaying ? "일시 정지" : "남길 구간 재생",
                       systemImage: model.transportPlaying ? "pause.fill" : "play.fill", action: model.playKeptRange)
                    .labelStyle(.iconOnly).disabled(!model.canToggleTransport)
                Button("자르기 초기화", systemImage: "arrow.counterclockwise", action: model.clearTrim)
                    .labelStyle(.iconOnly).disabled(model.keptFrames == model.editableFrames)
            }

            trimHandles

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { boundaryRow(.start); boundaryRow(.end) }
                VStack(spacing: 6) { boundaryRow(.start); boundaryRow(.end) }
            }
        }
        .font(.caption)
        .buttonStyle(.bordered)
        .popover(item: $entering) { boundary in
            frameEntryView(boundary)
                .onAppear { model.isEnteringTimelineText = true }
                .onDisappear { model.isEnteringTimelineText = false }
        }
    }

    private func boundaryRow(_ boundary: ClipTrim.Boundary) -> some View {
        let index = displayedFrame(boundary)
        let allowed = model.allowedTrimFrames(for: boundary)
        let isStart = boundary == .start
        return HStack(spacing: 6) {
            Button { model.seek(to: model.frame(at: boundary)) } label: {
                Label(title(boundary), systemImage: isStart ? "arrow.left.to.line" : "arrow.right.to.line")
            }
            .accessibilityLabel("\(title(boundary)) 이동")
            if let time = model.clip?.frames.timestamps[index] {
                Text(seconds(time.seconds)).monospacedDigit().foregroundStyle(.secondary)
            }
            Spacer(minLength: 2)
            frameStep(boundary, by: -1, allowed: allowed)
            Button {
                frameEntry = String(index + 1)
                entering = boundary
            } label: {
                Text("\(index + 1)번").monospacedDigit()
            }
            .accessibilityLabel("\(title(boundary)) 프레임 번호 입력")
            .accessibilityValue("\(index + 1)번")
            frameStep(boundary, by: 1, allowed: allowed)
            Button(isStart ? "현재 프레임부터" : "현재 프레임까지", systemImage: "scope") {
                model.trimAtPlayhead(boundary)
            }
            .labelStyle(.iconOnly)
            .keyboardShortcut(isStart ? "i" : "o", modifiers: [])
            .disabled(model.isEnteringTimelineText || !allowed.contains(model.frameIndex))
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func frameStep(_ boundary: ClipTrim.Boundary, by delta: Int, allowed: ClosedRange<Int>) -> some View {
        let next = model.frame(at: boundary) + delta
        return Button {
            model.setTrimBoundary(boundary, to: model.frame(at: boundary) + delta)
        } label: {
            Label(delta < 0 ? "\(title(boundary)) 1프레임 앞으로" : "\(title(boundary)) 1프레임 뒤로",
                  systemImage: delta < 0 ? "minus" : "plus").labelStyle(.iconOnly)
        }
        .buttonRepeatBehavior(.enabled)
        .disabled(!allowed.contains(next))
    }

    private func frameEntryView(_ boundary: ClipTrim.Boundary) -> some View {
        let allowed = model.allowedTrimFrames(for: boundary)
        let number = Int(frameEntry.trimmingCharacters(in: .whitespacesAndNewlines))
        let valid = number.flatMap { value in
            (allowed.lowerBound + 1...allowed.upperBound + 1).contains(value) ? value : nil
        }
        return VStack(alignment: .leading, spacing: 12) {
            Text("\(title(boundary)) 프레임").font(.headline)
            Text("\(allowed.lowerBound + 1)–\(allowed.upperBound + 1)번")
                .font(.caption).foregroundStyle(.secondary)
            TextField("프레임 번호", text: $frameEntry)
                .keyboardType(.numberPad)
                .textFieldStyle(.roundedBorder)
            HStack {
                Button("취소", role: .cancel) { entering = nil }
                Spacer()
                Button("적용") {
                    guard let valid else { return }
                    entering = nil
                    model.setTrimBoundary(boundary, to: valid - 1)
                }
                .buttonStyle(.borderedProminent)
                .disabled(valid == nil)
            }
        }
        .frame(minWidth: 200).padding(16)
    }

    private var trimHandles: some View {
        GeometryReader { geometry in
            let range = model.editableFrames
            let last = range.upperBound - range.lowerBound
            let width = max(1, geometry.size.width - 48)
            let centerY = geometry.size.height / 2
            let left = 24 + width * CGFloat(displayedFrame(.start) - range.lowerBound) / CGFloat(max(1, last))
            let right = last == 0 ? 24 + width : 24 + width * CGFloat(displayedFrame(.end) - range.lowerBound) / CGFloat(last)
            ZStack {
                Capsule().fill(.white.opacity(0.12)).frame(height: 6).padding(.horizontal, 24)
                Capsule().fill(.yellow).frame(width: max(2, right - left), height: 6)
                    .position(x: (left + right) / 2, y: centerY)
                handle(.start, x: left - 12, y: centerY, width: width, lastFrame: last)
                handle(.end, x: right + 12, y: centerY, width: width, lastFrame: last)
            }
            .coordinateSpace(name: "trimHandles")
        }
        .frame(height: 34)
    }

    private func handle(_ boundary: ClipTrim.Boundary, x: CGFloat, y: CGFloat, width: CGFloat, lastFrame: Int) -> some View {
        Capsule().fill(.yellow)
            .frame(width: 9, height: 24)
            .frame(width: 24, height: 34)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("trimHandles"))
                .updating($dragged) { value, state, _ in
                    state = DraggedBoundary(boundary: boundary,
                                            frame: dragFrame(boundary, translation: value.translation.width, width: width, last: lastFrame))
                }
                .onChanged { _ in if model.isPlaying { model.pause() } }
                .onEnded { value in
                    let frame = dragFrame(boundary, translation: value.translation.width, width: width, last: lastFrame)
                    model.setTrimBoundary(boundary, to: frame)
                })
            .position(x: x, y: y)
            .accessibilityHidden(true)
    }

    private func dragFrame(_ boundary: ClipTrim.Boundary, translation: CGFloat, width: CGFloat, last: Int) -> Int {
        let allowed = model.allowedTrimFrames(for: boundary)
        let offset = Int((translation / width * CGFloat(last)).rounded())
        return min(allowed.upperBound, max(allowed.lowerBound, model.frame(at: boundary) + offset))
    }

    private func displayedFrame(_ boundary: ClipTrim.Boundary) -> Int {
        if let dragged, dragged.boundary == boundary { return dragged.frame }
        return model.frame(at: boundary)
    }

    private func title(_ boundary: ClipTrim.Boundary) -> String { boundary == .start ? "시작점" : "끝점" }

    private func seconds(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(3))))초"
    }
}
