import SwiftUI
import UIKit
import ImageIO
import UniformTypeIdentifiers

/// The same handle editor is used on photos and on frames behind the video viewport.
struct PrivacyCanvas: View {
    let objects: [PrivacyMask]
    let frame: Int
    let selection: UUID?
    let drawing: PrivacyShape.Form?
    let size: CGSize
    let transform: ViewportTransform
    let select: (UUID) -> Void
    let finished: (PrivacyShape) -> Void
    var inspecting = false
    var editingMask: (UUID?) -> Void = { _ in }

    @State private var draft: PrivacyShape?
    @State private var drawnPoints: [CGPoint] = []
    @State private var vertex: Int?
    @State private var draggingObject: UUID?
    @State private var began = false
    @State private var interrupted = false
    @GestureState private var dragging = false

    var body: some View {
        ZStack {
            ForEach(objects) { mask in
                if let shape = mask.sample(at: frame)?.shape, mask.enabled || mask.id == selection {
                    let moving = mask.id == draggingObject ? draft ?? shape : shape
                    outline(moving, selected: mask.id == selection, locked: mask.locked)
                }
            }
            if draggingObject == nil, let draft { outline(draft, selected: true, locked: false) }
            Color.clear.contentShape(Rectangle())
                .gesture(gesture)
                .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                    guard !inspecting, drawing == nil, let mask = object(at: sourcePoint(tap.location)) else { return }
                    select(mask.id)
                })
                .accessibilityHidden(true)
        }
        .frame(width: size.width, height: size.height)
        .onChange(of: frame) { reset() }
        .onChange(of: drawing) { reset() }
        .onChange(of: inspecting) { _, active in
            if active { interrupted = dragging; reset() }
        }
        .onChange(of: dragging) { _, active in
            if !active { interrupted = false; reset() }
        }
        .onDisappear { reset() }
    }

    private func outline(_ shape: PrivacyShape, selected: Bool, locked: Bool) -> some View {
        ZStack {
            Path(shape.path(mapping: canvasPoint))
                .stroke(selected ? EditorPalette.accent : .cyan.opacity(0.7),
                        style: StrokeStyle(lineWidth: selected ? 2 : 1, dash: locked ? [4, 3] : []))
            if selected && !locked && (shape.form == .quad || shape.form == .polygon || shape.form == .bezier) {
                ForEach(shape.vertices.indices, id: \.self) { index in
                    Circle().fill(EditorPalette.accent)
                        .overlay { Circle().strokeBorder(.white, lineWidth: 1) }
                        .frame(width: 13, height: 13).position(canvasPoint(shape.vertices[index]))
                }
            }
        }
        .allowsHitTesting(false)
    }

    private var gesture: some Gesture {
        DragGesture(minimumDistance: 3)
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { value in
                if inspecting { interrupted = true; return }
                guard !interrupted else { return }
                let origin = sourcePoint(value.startLocation)
                let point = sourcePoint(value.location)
                if !began {
                    began = true
                    if drawing == nil {
                        let chosen = objects.first { $0.id == selection }
                        if let chosen, let shape = chosen.sample(at: frame)?.shape,
                           let handle = closestHandle(at: value.startLocation, in: shape), !chosen.locked {
                            draggingObject = chosen.id
                            vertex = handle
                        } else if let matched = object(at: origin) {
                            select(matched.id)
                            if !matched.locked { draggingObject = matched.id }
                        }
                    }
                }
                if hypot(value.translation.width, value.translation.height) >= 3, let draggingObject {
                    editingMask(draggingObject)
                }
                if let form = drawing {
                    if form == .freehand || form == .brush {
                        if drawnPoints.isEmpty { drawnPoints.append(origin) }
                        if let last = drawnPoints.last, drawnPoints.count < 240,
                           hypot(last.x - point.x, last.y - point.y) > 0.004 { drawnPoints.append(point) }
                        var shape = PrivacyShape(.zero, form: form)
                        shape.vertices = drawnPoints
                        draft = shape
                    } else {
                        draft = PrivacyShape(CGRect(x: origin.x, y: origin.y, width: point.x - origin.x,
                                                    height: point.y - origin.y).standardized, form: form)
                    }
                } else if let active = objects.first(where: { $0.id == draggingObject }),
                          var shape = active.sample(at: frame)?.shape {
                    if let vertex, shape.vertices.indices.contains(vertex) {
                        shape.vertices[vertex] = point
                        draft = shape
                    } else {
                        let bounds = shape.bounds
                        let dx = max(-bounds.minX, min(1 - bounds.maxX, point.x - origin.x))
                        let dy = max(-bounds.minY, min(1 - bounds.maxY, point.y - origin.y))
                        draft = shape.mapping { CGPoint(x: $0.x + dx, y: $0.y + dy) }
                    }
                }
            }
            .onEnded { value in
                if !inspecting, !interrupted, hypot(value.translation.width, value.translation.height) >= 3,
                   let draft, draft.isDrawable {
                    finished(draft)
                }
                reset()
                interrupted = false
            }
    }

    private func object(at point: CGPoint) -> PrivacyMask? {
        objects.reversed().first { mask in
            guard mask.enabled || mask.id == selection, let shape = mask.sample(at: frame)?.shape else { return false }
            return shape.path { $0 }.contains(point, using: .evenOdd)
        }
    }

    private func closestHandle(at point: CGPoint, in shape: PrivacyShape) -> Int? {
        guard shape.form == .quad || shape.form == .polygon || shape.form == .bezier else { return nil }
        let distances = shape.vertices.map { vertex -> CGFloat in
            let location = canvasPoint(vertex)
            return hypot(location.x - point.x, location.y - point.y)
        }
        guard let closest = distances.indices.min(by: { distances[$0] < distances[$1] }), distances[closest] < 22 else { return nil }
        return closest
    }

    private func canvasPoint(_ point: CGPoint) -> CGPoint {
        let visible = transform.visiblePoint(for: point)
        return CGPoint(x: visible.x * size.width, y: visible.y * size.height)
    }

    private func sourcePoint(_ point: CGPoint) -> CGPoint {
        let visible = CGPoint(x: point.x / max(1, size.width), y: point.y / max(1, size.height))
        let source = transform.sourcePoint(for: visible)
        return CGPoint(x: max(0, min(1, source.x)), y: max(0, min(1, source.y)))
    }

    private func reset() {
        draft = nil
        drawnPoints = []
        vertex = nil
        draggingObject = nil
        began = false
        editingMask(nil)
    }
}

struct PrivacyEffectControls: View {
    @Binding var effect: PrivacyEffect
    @State private var importingArtwork = false
    @State private var artworkError: String?

    var body: some View {
        Picker("효과", selection: $effect.style) {
            ForEach(PrivacyEffect.Style.allCases) { Text($0.title).tag($0) }
        }
        Menu("가림 프리셋") {
            ForEach(PrivacyEffect.Preset.allCases) { preset in
                Button(preset.rawValue) { effect = preset.effect }
            }
        }
        if [.mosaic, .gaussian, .box].contains(effect.style) {
            amount("강도", amount: $effect.strength, in: 0...100, unit: "%")
            if effect.strength == 0 { Text("효과 꺼짐").font(.caption).foregroundStyle(.orange) }
        }
        if effect.style == .mosaic {
            Toggle("객체 크기에 맞춰 블록 조절", isOn: $effect.automaticBlocks)
            if !effect.automaticBlocks {
                Toggle("정사각형 블록", isOn: $effect.lockBlockRatio)
                amount("가로 블록", amount: $effect.blockWidth, in: 2...220, unit: "px")
                if !effect.lockBlockRatio { amount("세로 블록", amount: $effect.blockHeight, in: 2...220, unit: "px") }
            }
        }
        if effect.style == .solid {
            ColorPicker("가림 색상", selection: Binding(get: {
                Color(red: effect.red, green: effect.green, blue: effect.blue)
            }, set: { color in
                let resolved = UIColor(color)
                var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 1
                if resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha) {
                    var next = effect
                    next.red = red
                    next.green = green
                    next.blue = blue
                    effect = next
                }
            }), supportsOpacity: false)
        }
        if effect.style == .image {
            Button(effect.artwork == nil ? "이미지 또는 로고 가져오기" : "이미지 바꾸기", systemImage: "photo") {
                importingArtwork = true
            }
            .fileImporter(isPresented: $importingArtwork, allowedContentTypes: [.image]) { result in
                switch result {
                case .success(let url):
                    do {
                        let access = url.startAccessingSecurityScopedResource()
                        defer { if access { url.stopAccessingSecurityScopedResource() } }
                        let options: [CFString: Any] = [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceCreateThumbnailWithTransform: true,
                            kCGImageSourceThumbnailMaxPixelSize: 512,
                        ]
                        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                              let data = UIImage(cgImage: image).pngData() else { throw MediaError.unreadable }
                        effect.artwork = data
                    } catch { artworkError = error.localizedDescription }
                case .failure(let error): artworkError = error.localizedDescription
                }
            }
            if let artworkError { Text(artworkError).font(.caption).foregroundStyle(.orange) }
        }
        DisclosureGroup("경계 및 불투명도") {
            amount("경계 여유", amount: $effect.padding, in: -30...120, unit: "px")
            amount("경계 부드러움", amount: $effect.feather, in: 0...40, unit: "px")
            amount("불투명도", amount: Binding(get: { effect.opacity * 100 }, set: { effect.opacity = $0 / 100 }), in: 0...100, unit: "%")
        }
        if effect.mayExpose || effect.padding < 0 {
            Label("원본 정보가 보일 수 있습니다. 개인정보에는 완전 가림을 사용하세요.", systemImage: "exclamationmark.shield")
                .font(.caption).foregroundStyle(.orange)
        }
    }

    private func amount(_ title: String, amount: Binding<Double>, in range: ClosedRange<Double>, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int(amount.wrappedValue)) \(unit)").monospacedDigit().foregroundStyle(.secondary)
            }.font(.caption)
            Slider(value: amount, in: range, step: 1).accessibilityLabel(title)
        }
    }
}

struct PrivacyGeometryControls: View {
    let shape: PrivacyShape
    let change: (PrivacyShape) -> Void

    var body: some View {
        Menu("모양 변환") {
            ForEach(PrivacyShape.Form.allCases.filter { $0 != .freehand && $0 != .brush }) { form in
                Button(form.title) {
                    if form == .polygon || form == .bezier || (form == .quad && shape.vertices.count == 4) {
                        var converted = shape
                        converted.form = form
                        change(converted)
                    } else { change(PrivacyShape(shape.bounds, form: form)) }
                }
            }
        }
        ControlGroup {
            Button("왼쪽으로 회전", systemImage: "rotate.left") { rotate(-5) }
            Button("오른쪽으로 회전", systemImage: "rotate.right") { rotate(5) }
            Button("마스크 축소", systemImage: "minus.magnifyingglass") { resize(0.95) }
            Button("마스크 확대", systemImage: "plus.magnifyingglass") { resize(1.05) }
        }.labelStyle(.iconOnly)
        ControlGroup {
            Button("왼쪽으로 미세 이동", systemImage: "arrow.left") { move(-0.001, 0) }
            Button("위로 미세 이동", systemImage: "arrow.up") { move(0, -0.001) }
            Button("아래로 미세 이동", systemImage: "arrow.down") { move(0, 0.001) }
            Button("오른쪽으로 미세 이동", systemImage: "arrow.right") { move(0.001, 0) }
        }.labelStyle(.iconOnly)
        if shape.form == .polygon {
            ControlGroup {
                Button("꼭짓점 추가", systemImage: "plus") {
                    guard shape.vertices.count < 128 else { return }
                    var next = shape
                    let pairs = zip(next.vertices, Array(next.vertices.dropFirst()) + [next.vertices[0]])
                    guard let edge = pairs.enumerated().max(by: { distance($0.element) < distance($1.element) }) else { return }
                    let (a, b) = edge.element
                    next.vertices.insert(CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), at: edge.offset + 1)
                    change(next)
                }
                Button("마지막 꼭짓점 삭제", systemImage: "minus") {
                    guard shape.vertices.count > 3 else { return }
                    var next = shape
                    next.vertices.removeLast()
                    change(next)
                }
            }
            .labelStyle(.iconOnly)
        }
    }

    private func distance(_ pair: (CGPoint, CGPoint)) -> CGFloat {
        hypot(pair.0.x - pair.1.x, pair.0.y - pair.1.y)
    }

    private func resize(_ factor: CGFloat) {
        let box = shape.bounds
        change(shape.fitted(to: box.insetBy(dx: box.width * (1 - factor) / 2, dy: box.height * (1 - factor) / 2)))
    }

    private func move(_ x: CGFloat, _ y: CGFloat) {
        change(shape.mapping { CGPoint(x: $0.x + x, y: $0.y + y) })
    }

    private func rotate(_ degrees: Double) {
        let center = CGPoint(x: shape.bounds.midX, y: shape.bounds.midY)
        let angle = degrees * .pi / 180
        var next = shape.mapping { point in
            let x = point.x - center.x, y = point.y - center.y
            return CGPoint(x: center.x + cos(angle) * x - sin(angle) * y,
                           y: center.y + sin(angle) * x + cos(angle) * y)
        }
        if next.form == .rectangle { next.form = .quad }
        change(next)
    }
}
