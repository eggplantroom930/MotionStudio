import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

private struct TimelineDragItem: Codable, Transferable {
    enum Kind: String, Codable { case source, cut }
    let kind: Kind
    let id: UUID?
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "com.eggplantroom930.motionstudio.timeline-item"))
    }
}

@MainActor
struct TimelineMediaBin: View {
    @ObservedObject var model: EditorModel
    let add: () -> Void
    let relink: (UUID?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("미디어").font(.headline)
                Spacer()
                Button("영상 추가", systemImage: "plus", action: add).labelStyle(.iconOnly)
                    .disabled(model.isBusy || model.currentProject == nil)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if let primary = model.primaryMedia { row(primary, id: nil) }
                    ForEach(model.timelineMedia) { row($0, id: $0.id) }
                }
            }
        }
        .padding(12)
        .background(EditorPalette.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    private func row(_ source: TimelineSource, id: UUID?) -> some View {
        HStack(spacing: 8) {
            TimelineClipAssets(model: model, source: id, start: source.firstTime?.time ?? .zero,
                               duration: source.duration.time, count: 1, audio: false)
                .frame(width: 54, height: 35)
                .clipShape(.rect(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 2) {
                Text(source.fileName).font(.caption.weight(.semibold)).lineLimit(1)
                Text("\(source.width) × \(source.height) · \(source.duration.time.seconds.formatted(.number.precision(.fractionLength(1))))초")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                if source.hasAudio { Label("오디오 포함", systemImage: "waveform").font(.caption2).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            Button("타임라인에 추가", systemImage: "plus", action: { model.insertTimelineMedia(id) }).labelStyle(.iconOnly)
                .buttonStyle(.borderless).disabled(model.isBusy)
        }
        .padding(5)
        .background(.white.opacity(0.035), in: .rect(cornerRadius: 6))
        .draggable(TimelineDragItem(kind: .source, id: id))
        .contextMenu {
            Button("원본 다시 연결", systemImage: "link") { relink(id) }.disabled(model.isBusy)
        }
    }
}

@MainActor
struct SequenceTimelineView: View {
    @ObservedObject var model: EditorModel
    @State private var zoom: Double = 64
    @GestureState private var pinched: CGFloat = 1
    @State private var dropCut: UUID?
    @State private var dropAtEnd = false

    var body: some View {
        VStack(spacing: 6) {
            toolbar
            tracks
        }
        .padding(10)
        .background(EditorPalette.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    private var pointsPerSecond: Double { min(480, max(12, zoom * pinched)) }
    private var toolbar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 7) {
                Button("이전 작업", systemImage: "arrow.uturn.backward", action: model.undoTimelineEdit)
                    .labelStyle(.iconOnly).keyboardShortcut("z").disabled(!model.canUndoTimeline)
                Button("다시 실행", systemImage: "arrow.uturn.forward", action: model.redoTimelineEdit)
                    .labelStyle(.iconOnly).keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedoTimeline)
                Divider().frame(height: 18)
                Button("분할", systemImage: "scissors", action: model.splitAtPlayhead)
                    .keyboardShortcut("s", modifiers: []).disabled(!model.canSplitAtPlayhead)
                Button("삭제", systemImage: "trash") { model.deleteTimelineCut(ripple: false) }
                    .keyboardShortcut(.delete, modifiers: []).disabled(model.isBusy || !model.hasTimelineSelection)
                Button("리플 삭제", systemImage: "arrow.left.to.line") { model.deleteTimelineCut(ripple: true) }
                    .keyboardShortcut(.delete, modifiers: .shift).disabled(model.isBusy || !model.hasTimelineSelection)
                Button("복제", systemImage: "plus.square.on.square", action: model.duplicateTimelineCut)
                    .labelStyle(.iconOnly).keyboardShortcut("d").disabled(model.isBusy || !model.hasTimelineSelection)
                Divider().frame(height: 18)
                Button("스냅", systemImage: "link") { model.timelineSnapping.toggle() }
                    .tint(model.timelineSnapping ? EditorPalette.accent : .secondary)
                    .accessibilityAddTraits(model.timelineSnapping ? .isSelected : [])
                    .keyboardShortcut("n", modifiers: [])
                Button("타임라인 축소", systemImage: "minus.magnifyingglass") { setZoom(zoom / 1.3) }
                    .labelStyle(.iconOnly).keyboardShortcut("-", modifiers: [])
                Button("타임라인 확대", systemImage: "plus.magnifyingglass") { setZoom(zoom * 1.3) }
                    .labelStyle(.iconOnly).keyboardShortcut("=", modifiers: [])
                Picker("미리보기", selection: $model.previewQuality) {
                    ForEach(PreviewFrame.Quality.allCases) { Text($0.rawValue).tag($0) }
                }.fixedSize()
                Text(timecode(model.timelinePlayhead.seconds)).monospacedDigit().foregroundStyle(.secondary)
                if let original = model.timelineSource(model.currentSourceID), let kept = model.keptDuration {
                    Text("원본 \(seconds(original.duration.time)) · 선택 \(seconds(kept)) · 전체 \(seconds(model.editSequence.duration))")
                        .foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .font(.caption)
            .buttonStyle(.bordered)
            .disabled(model.isEnteringTimelineText)
        }
        .scrollIndicators(.hidden)
    }

    private var tracks: some View {
        let sequence = model.displaySequence
        let projectSeconds = max(0, sequence.duration.seconds)
        return GeometryReader { available in
            let width = max(available.size.width, projectSeconds * pointsPerSecond + 44)
            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 3) {
                    ruler(width: width, seconds: projectSeconds)
                    LazyHStack(spacing: 0) {
                        ForEach(sequence.placements) { placement in
                            let duration = placement.cut.gapBefore?.time.seconds ?? 0
                            gap(duration, startingAt: placement.start.seconds - duration)
                            clip(placement)
                        }
                        gap(sequence.tailGap?.time.seconds ?? 0, startingAt: sequence.placements.last?.end.seconds ?? 0)
                        endDrop
                    }
                    .frame(height: 62)
                }
                .frame(width: width, alignment: .leading)
                .overlay(alignment: .topLeading) {
                    Rectangle().fill(.orange).frame(width: 1, height: 90)
                        .offset(x: max(0, model.timelinePlayhead.seconds * pointsPerSecond))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .simultaneousGesture(MagnifyGesture().updating($pinched) { value, scale, _ in scale = value.magnification }
                .onEnded { value in setZoom(zoom * value.magnification) })
            .defaultScrollAnchor(.leading)
        }
        .frame(height: 91)
    }

    private func ruler(width: Double, seconds: Double) -> some View {
        let rate = pointsPerSecond
        let step = [0.1, 0.25, 0.5, 1, 2, 5, 10, 30, 60, 120].first { $0 * rate >= 67 } ?? 120
        return LazyHStack(spacing: 0) {
            ForEach(0...max(1, Int(seconds / step)), id: \.self) { index in
                VStack(alignment: .leading, spacing: 1) {
                    Text(timecode(Double(index) * step)).font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary)
                    Rectangle().fill(.secondary).frame(width: 1, height: 7)
                }
                .frame(width: step * rate, alignment: .leading)
            }
        }
        .frame(width: width, height: 23, alignment: .leading).clipped()
        .contentShape(Rectangle())
        .onTapGesture { location in model.seekTimeline(to: CMTime(seconds: location.x / rate, preferredTimescale: 600_000)) }
        .accessibilityLabel("시간 눈금")
    }

    @ViewBuilder
    private func gap(_ duration: Double, startingAt start: Double) -> some View {
        if duration > 0 {
            VStack(spacing: 2) {
                RoundedRectangle(cornerRadius: 3).fill(.black.opacity(0.27)).frame(height: 42)
                RoundedRectangle(cornerRadius: 3).fill(.black.opacity(0.17)).frame(height: 18)
            }
            .frame(width: duration * pointsPerSecond)
            .contentShape(Rectangle())
            .onTapGesture { point in
                model.seekTimeline(to: CMTime(seconds: start + point.x / pointsPerSecond, preferredTimescale: 600_000))
            }
        }
    }

    private func clip(_ placement: EditSequence.Placement) -> some View {
        let cut = placement.cut
        let width = max(1, placement.duration.seconds * pointsPerSecond)
        let selected = cut.id == model.activeCutID || (!model.timelineEnabled && model.hasTimelineSelection)
        let source = model.timelineSource(cut.sourceID)
        let start = cut.sourceStart?.time ?? source?.firstTime?.time ?? .zero
        return VStack(spacing: 2) {
            TimelineClipAssets(model: model, source: cut.sourceID, start: start, duration: placement.duration,
                               count: min(8, max(1, Int(width / 105) + 1)), audio: false)
                .frame(height: 42)
                .overlay(alignment: .bottomLeading) {
                    Text(source?.fileName ?? "영상").font(.caption2.weight(.semibold)).lineLimit(1)
                        .padding(.horizontal, 4).padding(.vertical, 2).background(.black.opacity(0.65))
                }
                .clipShape(.rect(cornerRadius: 4))
                .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(selected ? EditorPalette.accent : .white.opacity(0.16), lineWidth: selected ? 2 : 1) }
                .overlay(alignment: .leading) { if selected && width > 26 { trimHandle(.start) } }
                .overlay(alignment: .trailing) { if selected && width > 26 { trimHandle(.end) } }
            TimelineClipAssets(model: model, source: cut.sourceID, start: start, duration: placement.duration, count: 0,
                               audio: source?.hasAudio == true)
                .frame(height: 18)
                .clipShape(.rect(cornerRadius: 3))
        }
        .frame(width: width)
        .contentShape(Rectangle())
        .onTapGesture { if model.timelineEnabled { model.selectCut(cut.id) } }
        .draggable(TimelineDragItem(kind: .cut, id: cut.id))
        .dropDestination(for: TimelineDragItem.self) { items, _ in accept(items, before: cut.id) } isTargeted: { on in
            if on { dropCut = cut.id }
            else if dropCut == cut.id { dropCut = nil }
        }
        .overlay(alignment: .leading) { if dropCut == cut.id { Rectangle().fill(.orange).frame(width: 3).allowsHitTesting(false) } }
        .accessibilityLabel(source?.fileName ?? "영상 컷")
    }

    private func trimHandle(_ boundary: ClipTrim.Boundary) -> some View {
        Capsule().fill(EditorPalette.accent).frame(width: 5, height: 24)
            .frame(width: 16, height: 40)
            .contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance: 3).onEnded { value in
                model.trimInTimeline(boundary, by: value.translation.width / pointsPerSecond, snapTolerance: 10 / pointsPerSecond)
            })
            .accessibilityHidden(true)
    }

    private var endDrop: some View {
        Rectangle().fill(dropAtEnd ? .orange.opacity(0.32) : .white.opacity(0.045))
            .frame(width: 44, height: 62)
            .overlay { Image(systemName: "plus").font(.caption).foregroundStyle(.secondary) }
            .dropDestination(for: TimelineDragItem.self) { items, _ in accept(items, before: nil) } isTargeted: { dropAtEnd = $0 }
            .accessibilityLabel("타임라인 끝에 놓기")
    }

    private func accept(_ items: [TimelineDragItem], before target: UUID?) -> Bool {
        guard let item = items.first, !model.isBusy else { return false }
        if item.kind == .source { model.insertTimelineMedia(item.id, before: target) }
        else if let id = item.id { model.moveTimelineCut(id, before: target) }
        return true
    }

    private func setZoom(_ value: Double) { zoom = min(480, max(12, value)) }
    private func seconds(_ time: CMTime) -> String { time.seconds.formatted(.number.precision(.fractionLength(2))) + "초" }
    private func timecode(_ time: Double) -> String {
        guard time.isFinite, time >= 0 else { return "00:00:00:00" }
        let fps = max(1, Int((model.primaryMedia?.frameRate ?? 30).rounded()))
        let position = Int((time * Double(fps)).rounded(.down))
        let seconds = position / fps
        return String(format: "%02d:%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60, position % fps)
    }
}

@MainActor
private struct TimelineClipAssets: View {
    let model: EditorModel
    let source: UUID?
    let start: CMTime
    let duration: CMTime
    let count: Int
    let audio: Bool
    @State private var images: [CGImage] = []
    @State private var peaks: [Float] = []

    var body: some View {
        GeometryReader { size in
            if audio {
                Canvas { context, canvas in
                    guard !peaks.isEmpty else { return }
                    var path = Path()
                    for index in peaks.indices {
                        let x = Double(index) / Double(peaks.count - 1) * canvas.width
                        let height = CGFloat(sqrt(peaks[index])) * canvas.height * 0.48
                        path.move(to: CGPoint(x: x, y: canvas.height / 2 - height))
                        path.addLine(to: CGPoint(x: x, y: canvas.height / 2 + height))
                    }
                    context.stroke(path, with: .color(.teal), lineWidth: 0.8)
                }.background(.teal.opacity(0.14))
            } else if count > 0 {
                HStack(spacing: 0) {
                    ForEach(images.indices, id: \.self) { index in
                        Image(decorative: images[index], scale: 1).resizable().scaledToFill()
                            .frame(width: size.size.width / CGFloat(images.count), height: size.size.height).clipped()
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).background(.white.opacity(0.07))
            } else { Rectangle().fill(.white.opacity(0.045)) }
        }
        .task(id: "\(model.currentProject?.id.uuidString ?? "")-\(source?.uuidString ?? "primary")-\(start.seconds)-\(duration.seconds)-\(count)-\(audio)") {
            guard let url = try? await model.timelineURL(source) else { return }
            if audio {
                let values = try? await TimelineAssets.shared.waveform(url: url, start: start, duration: duration)
                if !Task.isCancelled { peaks = values ?? [] }
            } else if count > 0 {
                let values = await TimelineAssets.shared.thumbnails(url: url, start: start, duration: duration, count: count)
                if !Task.isCancelled { images = values }
            }
        }
        .accessibilityHidden(true)
    }
}
