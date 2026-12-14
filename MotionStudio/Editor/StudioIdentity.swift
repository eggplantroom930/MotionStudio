import ImageIO
import PhotosUI
import SwiftUI
import UIKit

enum StudioIcon: String, CaseIterable, Identifiable {
    case slate, indigo, ember

    var id: Self { self }

    var title: String {
        switch self {
        case .slate: "슬레이트"
        case .indigo: "인디고"
        case .ember: "엠버"
        }
    }

    var color: Color {
        switch self {
        case .slate: Color(red: 0.14, green: 0.18, blue: 0.24)
        case .indigo: Color(red: 0.30, green: 0.21, blue: 0.67)
        case .ember: Color(red: 0.62, green: 0.25, blue: 0.17)
        }
    }

    var alternateName: String? {
        switch self {
        case .slate: nil
        case .indigo: "IconIndigo"
        case .ember: "IconEmber"
        }
    }
}

@MainActor
final class StudioIdentity: ObservableObject {
    static let defaultName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "MotionStudio"
    private let defaults = UserDefaults.standard
    private static let imageURL = URL.applicationSupportDirectory.appending(path: "WorkspaceIcon.jpg")

    @Published var name: String {
        didSet { defaults.set(name, forKey: "workspace.displayName") }
    }
    @Published private(set) var icon: StudioIcon
    @Published private(set) var customImage: UIImage?

    init() {
        let defaults = UserDefaults.standard
        name = defaults.string(forKey: "workspace.displayName") ?? Self.defaultName
        icon = defaults.string(forKey: "workspace.icon").flatMap(StudioIcon.init(rawValue:)) ?? .slate
        customImage = UIImage(contentsOfFile: Self.imageURL.path)
    }

    var displayName: String {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? Self.defaultName : String(cleaned.prefix(32))
    }

    func select(_ choice: StudioIcon) throws {
        try clearImage()
        icon = choice
        defaults.set(choice.rawValue, forKey: "workspace.icon")
    }

    func importImage(_ bytes: Data) throws {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 512
        ]
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.9) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try FileManager.default.createDirectory(at: Self.imageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: Self.imageURL, options: .atomic)
        customImage = UIImage(data: data)
    }

    func clearImage() throws {
        if FileManager.default.fileExists(atPath: Self.imageURL.path) {
            try FileManager.default.removeItem(at: Self.imageURL)
        }
        customImage = nil
    }
}

struct StudioBadge: View {
    var icon: StudioIcon
    var image: UIImage? = nil
    var size: CGFloat = 38

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24)
            .fill(icon.color.gradient)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill().frame(width: size, height: size)
                } else {
                    Image(systemName: "scope")
                        .font(.system(size: size * 0.55, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.24))
            .accessibilityHidden(true)
    }
}

struct StudioIdentitySettings: View {
    @ObservedObject var identity: StudioIdentity
    @ObservedObject var models: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var selection: PhotosPickerItem?
    @State private var error: String?
    @State private var homeIcon = UIApplication.shared.alternateIconName
    @State private var changingHomeIcon = false

    var body: some View {
        NavigationStack {
            Form {
                Section("AI 및 분석") {
                    NavigationLink("AI 모델 관리 및 벤치마크") {
                        PrivacyModelManager(clip: models.clip, frame: models.frameIndex, cameraModel: $models.trackingMode,
                                            pointModel: $models.cinematicEngine, onChange: { models.privacyModelRevision += 1 })
                    }
                }
                Section("작업 화면") {
                    HStack(spacing: 14) {
                        StudioBadge(icon: identity.icon, image: identity.customImage, size: 54)
                        TextField("표시 이름", text: $identity.name)
                            .onChange(of: identity.name) { _, name in
                                if name.count > 32 { identity.name = String(name.prefix(32)) }
                            }
                    }
                    if identity.name != StudioIdentity.defaultName {
                        Button("기본 이름으로 복원") { identity.name = StudioIdentity.defaultName }
                    }
                    ForEach(StudioIcon.allCases) { icon in
                        Button {
                            perform { try identity.select(icon) }
                        } label: {
                            iconRow(icon, selected: identity.customImage == nil && icon == identity.icon)
                        }
                    }
                    PhotosPicker(selection: $selection, matching: .images) {
                        Label("내 사진을 아이콘으로 사용", systemImage: "photo")
                    }
                    if identity.customImage != nil {
                        Button("사진 아이콘 지우기") { perform { try identity.clearImage() } }
                    }
                }
                Section {
                    ForEach(StudioIcon.allCases) { icon in
                        Button {
                            guard icon.alternateName != homeIcon else { return }
                            Task { await changeHomeIcon(to: icon) }
                        } label: {
                            iconRow(icon, selected: icon.alternateName == homeIcon)
                        }
                    }
                    .disabled(changingHomeIcon || !UIApplication.shared.supportsAlternateIcons)
                } header: {
                    Text("iPad 홈 화면 아이콘")
                } footer: {
                    Text("홈 화면에서 원하는 이름이나 사진을 쓰려면 단축어 앱에서 ‘앱 열기’를 추가하고 홈 화면에 배치하세요.")
                }
            }
            .navigationTitle("이름 및 아이콘")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("완료") { dismiss() } } }
            .task(id: selection) {
                guard let selection else { return }
                do {
                    guard let data = try await selection.loadTransferable(type: Data.self) else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    try Task.checkCancellation()
                    try identity.importImage(data)
                    self.selection = nil
                } catch is CancellationError {
                    return
                } catch {
                    self.selection = nil
                    self.error = error.localizedDescription
                }
            }
            .alert("아이콘을 변경할 수 없습니다", isPresented: Binding(
                get: { error != nil }, set: { if !$0 { error = nil } }
            )) { Button("확인") { error = nil } } message: { Text(error ?? "") }
        }
    }

    private func iconRow(_ icon: StudioIcon, selected: Bool) -> some View {
        HStack {
            StudioBadge(icon: icon, size: 32)
            Text(icon.title).foregroundStyle(.primary)
            Spacer()
            if selected { Image(systemName: "checkmark").foregroundStyle(EditorPalette.accent) }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func changeHomeIcon(to icon: StudioIcon) async {
        changingHomeIcon = true
        defer { changingHomeIcon = false }
        do {
            try await UIApplication.shared.setAlternateIconName(icon.alternateName)
            homeIcon = UIApplication.shared.alternateIconName
        } catch { self.error = error.localizedDescription }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { self.error = error.localizedDescription }
    }
}
