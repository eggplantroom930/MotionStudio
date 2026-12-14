import SwiftUI

struct PrivacyInspector: View {
    @ObservedObject var model: EditorModel
    let openModels: () -> Void
    @State private var scope: EditorModel.PrivacyScope = .cut
    @State private var useRegion = false
    @State private var detectionKind = PrivacyKind.plate
    @State private var keyframeCopy: PrivacySample?
    @State private var editAtKeyframe = false
    @State private var confirmingClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("가림 및 마스크", systemImage: "eye.slash").font(.headline)
                Spacer()
                Button("AI 모델", systemImage: "cpu", action: openModels).labelStyle(.iconOnly)
            }
            .accessibilityIdentifier("privacy-inspector")
            Picker("자동 감지 유형", selection: $detectionKind) {
                Text("번호판").tag(PrivacyKind.plate)
                Text("얼굴").tag(PrivacyKind.face)
            }
            .pickerStyle(.segmented)
            let active = PrivacyModel.selected(for: detectionKind)
            Text(active.title).font(.caption).foregroundStyle(.secondary)
                .id(model.privacyModelRevision)
            Picker("분석 범위", selection: $scope) {
                ForEach(EditorModel.PrivacyScope.allCases) { Text($0.rawValue).tag($0) }
            }
            Toggle("선택한 마스크 안에서 감지", isOn: $useRegion)
            Button("자동 감지", systemImage: "viewfinder") {
                model.scanPrivacy(detectionKind, scope: scope, region: useRegion ? model.currentPrivacySample?.shape?.bounds : nil)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.isBusy || model.clip == nil || (useRegion && model.currentPrivacySample?.shape == nil))
            if active.requiresONNX && PrivacyModelFiles.installedURL(for: active) == nil {
                Button("선택 모델 설치", action: openModels).font(.caption)
            }

            DisclosureGroup("고급 분석") {
                VStack(alignment: .leading, spacing: 7) {
                    value("감지 신뢰도", Binding(get: { Double(model.privacySettings.threshold) },
                                           set: { model.privacySettings.threshold = Float($0) }), range: 0.10...0.90)
                    value("중복 검출 기준", $model.privacySettings.overlap, range: 0.15...0.8)
                    value("재감지 주기 · 초", $model.privacySettings.redetectInterval, range: 0.08...1.5)
                    value("추적 신뢰도", Binding(get: { Double(model.privacySettings.minimumTrackingConfidence) },
                                           set: { model.privacySettings.minimumTrackingConfidence = Float($0) }), range: 0.15...0.90)
                    value("크기 안정화", $model.privacySettings.stability, range: 0...1)
                    Stepper("타일 열 \(model.privacySettings.tiles)", value: $model.privacySettings.tiles, in: 1...4)
                    value("타일 중첩", $model.privacySettings.tileOverlap, range: 0...0.45)
                    Stepper("최대 동시 객체 \(model.privacySettings.maximumObjects)", value: $model.privacySettings.maximumObjects, in: 1...48)
                    Picker("추적 분석 긴 변", selection: $model.privacySettings.proxyEdge) {
                        ForEach([CGFloat(720), 960, 1280, 1600, 2048], id: \.self) { Text("\(Int($0)) px").tag($0) }
                    }
                    Toggle("감지 영역 확대 재검사", isOn: $model.privacySettings.refineDetections)
                    Text("분석 설정은 다음 자동 감지나 추적부터 적용됩니다.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                Menu("마스크 추가", systemImage: "plus") {
                    ForEach(PrivacyShape.Form.allCases) { form in
                        Button(form.title) { model.pause(); model.privacyDrawing = form }
                    }
                }
                Spacer()
                Button("이전 마스크 편집", systemImage: "arrow.uturn.backward", action: model.undoPrivacy)
                    .labelStyle(.iconOnly).disabled(!model.canUndoPrivacy)
                Button("마스크 편집 다시 실행", systemImage: "arrow.uturn.forward", action: model.redoPrivacy)
                    .labelStyle(.iconOnly).disabled(!model.canRedoPrivacy)
            }
            .disabled(model.clip == nil || model.isBusy)
            if let drawing = model.privacyDrawing {
                HStack {
                    Text("\(drawing.title)을 미리보기에서 드래그하세요.").font(.caption)
                    Spacer()
                    Button("취소") { model.privacyDrawing = nil }
                }
            }
            ForEach(model.privacyObjects) { mask in row(mask) }
            if let mask = model.selectedPrivacyMask { controls(mask) }
            if model.plateMasks?.hasDetections == true || !(model.plateMasks?.reviewKinds ?? []).isEmpty {
                Divider()
                Button("다음 오류 또는 미분석 프레임", systemImage: "exclamationmark.triangle", action: model.jumpPrivacyIssue)
                Button("이 컷 가림 검토 완료", systemImage: "checkmark.shield", action: model.confirmPrivacyReview)
                Button("모든 가림 초기화", role: .destructive) { confirmingClear = true }
                    .confirmationDialog("저장된 가림 마스크를 초기화할까요?", isPresented: $confirmingClear) {
                        Button("가림 초기화", role: .destructive, action: model.clearPlateMasks)
                    }
            }
        }
    }

    private func row(_ object: PrivacyMask) -> some View {
        let sample = object.sample(at: model.frameIndex)
        return HStack(spacing: 7) {
            Button { model.privacySelection = object.id; model.privacyDrawing = nil } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(object.name).font(.subheadline)
                    HStack(spacing: 4) {
                        Text(sample?.state.title ?? "미분석")
                        if let confidence = sample?.confidence { Text("\(Int(confidence * 100))%") }
                    }
                    .font(.caption2)
                    .foregroundStyle(sample?.state == .lost || sample?.state == .uncertain ? .orange : .secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.plain)
            Button(object.enabled ? "마스크 숨기기" : "마스크 표시", systemImage: object.enabled ? "eye" : "eye.slash") {
                model.updatePrivacy(object.id) { $0.enabled.toggle() }
            }
            .labelStyle(.iconOnly)
            Button(object.locked ? "잠금 해제" : "마스크 잠금", systemImage: object.locked ? "lock.fill" : "lock.open") {
                model.updatePrivacy(object.id) { $0.locked.toggle() }
            }
            .labelStyle(.iconOnly)
        }
        .padding(7)
        .background(model.privacySelection == object.id ? EditorPalette.accent.opacity(0.20) : EditorPalette.surface,
                    in: RoundedRectangle(cornerRadius: 6))
    }

    private func controls(_ mask: PrivacyMask) -> some View {
        Group {
            Divider()
            TextField("마스크 이름", text: Binding(get: { mask.name }, set: { name in
                model.updatePrivacy(mask.id, remember: false) { $0.name = String(name.prefix(60)) }
            }))
            Picker("객체 종류", selection: Binding(get: { mask.kind }, set: { kind in model.updatePrivacy(mask.id) { $0.kind = kind } })) {
                ForEach(PrivacyKind.allCases) { Text($0.title).tag($0) }
            }
            if let shape = model.currentPrivacySample?.shape {
                PrivacyGeometryControls(shape: shape, change: model.editPrivacyShape)
                Button("현재 프레임 Vision 전경 분할", systemImage: "person.and.background.dotted", action: model.segmentPrivacy)
            }
            Toggle("영역 바깥 가리기", isOn: Binding(get: { mask.inverted }, set: { inverted in
                model.updatePrivacy(mask.id) { $0.inverted = inverted }
            }))
            ControlGroup {
                Button("마스크 복제", systemImage: "plus.square.on.square") { model.duplicatePrivacy(mask) }
                Button(role: .destructive) { model.deletePrivacy(mask) } label: { Label("마스크 삭제", systemImage: "trash") }
            }.labelStyle(.iconOnly)
            DisclosureGroup("키프레임과 객체 추적") {
                keyframes(mask)
            }
            Toggle("이 키프레임의 효과만 수정", isOn: $editAtKeyframe)
                .disabled(model.currentPrivacySample?.shape == nil)
            PrivacyEffectControls(effect: Binding(get: {
                editAtKeyframe ? model.currentPrivacySample?.effect ?? mask.effect : mask.effect
            }, set: { effect in
                let sample = model.currentPrivacySample
                model.updatePrivacy(mask.id) { selected in
                    if editAtKeyframe, var sample, sample.shape != nil {
                        sample.state = .manual
                        sample.effect = effect
                        selected.set(sample)
                    } else { selected.effect = effect }
                }
            }))
            Menu("효과 일괄 적용") {
                Button("모든 번호판") { model.applyPrivacyEffect(mask.effect, kind: .plate) }
                Button("모든 얼굴") { model.applyPrivacyEffect(mask.effect, kind: .face) }
                Button("모든 마스크") { model.applyPrivacyEffect(mask.effect, kind: nil) }
            }
        }
        .disabled(model.isBusy || mask.locked)
    }

    private func keyframes(_ mask: PrivacyMask) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("마스크 추적 엔진", selection: Binding(get: { mask.trackingMode }, set: { mode in
                model.updatePrivacy(mask.id) { $0.trackingMode = mode }
            })) {
                ForEach(TrackingMode.available) { Text($0.title).tag($0) }
            }
            Picker("키프레임 보간", selection: Binding(get: { mask.interpolation }, set: { mode in
                model.updatePrivacy(mask.id) { $0.interpolation = mode }
            })) {
                ForEach(PrivacyMask.Interpolation.allCases) { Text($0.rawValue).tag($0) }
            }
            ControlGroup {
                Button("이전 키프레임", systemImage: "backward.end") { model.jumpPrivacyKeyframe(next: false) }
                Button("키프레임 추가", systemImage: "diamond") {
                    if let shape = model.currentPrivacySample?.shape { model.editPrivacyShape(shape) }
                }
                .disabled(model.currentPrivacySample?.shape == nil)
                Button("다음 키프레임", systemImage: "forward.end") { model.jumpPrivacyKeyframe(next: true) }
            }
            .labelStyle(.iconOnly)
            Menu("키프레임 편집") {
                Button("현재 키프레임 복사") { keyframeCopy = model.currentPrivacySample }
                    .disabled(model.currentPrivacySample?.shape == nil)
                Button("여기에 붙여넣기") {
                    guard var sample = keyframeCopy else { return }
                    sample.frame = model.frameIndex
                    sample.state = .manual
                    model.updatePrivacy(mask.id) { $0.set(sample) }
                }.disabled(keyframeCopy?.shape == nil)
                Button("현재 수동 키프레임 삭제", role: .destructive) {
                    model.updatePrivacy(mask.id) { $0.samples.removeAll { $0.frame == model.frameIndex && $0.state == .manual } }
                }
                .disabled(model.currentPrivacySample?.state != .manual)
            }
            Menu("컷 범위에서 추적") {
                ForEach(PrivacyDirection.allCases) { direction in
                    Button(direction.rawValue) { model.retrackPrivacy(direction, betweenKeys: false) }
                }
                Button("인접 수동 키프레임 사이 재추적") { model.retrackPrivacy(.both, betweenKeys: true) }
            }
            .disabled(model.currentPrivacySample?.shape == nil)
        }
        .padding(.vertical, 6)
    }

    private func value(_ label: String, _ value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            LabeledContent(label, value: value.wrappedValue.formatted(.number.precision(.fractionLength(2))))
                .font(.caption)
            Slider(value: value, in: range, step: 0.01).accessibilityLabel(label)
        }
    }
}
