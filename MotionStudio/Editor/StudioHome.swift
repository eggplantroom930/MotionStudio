import SwiftUI

struct StudioHome: View {
    @ObservedObject var identity: StudioIdentity
    let hasOpenProject: Bool
    let isOpeningProject: Bool
    let openPhotos: () -> Void
    let openFiles: () -> Void
    let openPhotoEditor: () -> Void
    let openProjects: () -> Void
    let openSettings: () -> Void
    let resumeEditing: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                HStack(spacing: 16) {
                    StudioBadge(icon: identity.icon, image: identity.customImage, size: 58)
                    Text(identity.displayName)
                        .font(.largeTitle.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    if hasOpenProject {
                        Button("편집 계속", systemImage: "arrow.right", action: resumeEditing)
                            .buttonStyle(.bordered)
                    }
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { entries }
                    VStack(spacing: 12) { entries }
                }
                AppVersionView()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(maxWidth: 900)
            .padding(.horizontal, 24)
            .padding(.vertical, 32)
            .frame(maxWidth: .infinity, alignment: .top)
            .disabled(isOpeningProject)
        }
        .overlay {
            if isOpeningProject {
                ProgressView("프로젝트를 여는 중")
                    .padding(18)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    @ViewBuilder
    private var entries: some View {
        Menu {
            Button("사진 앱에서 영상", systemImage: "film", action: openPhotos)
            Button("파일 앱에서 영상", systemImage: "folder", action: openFiles)
            Button("사진 번호판 가리기", systemImage: "photo.on.rectangle", action: openPhotoEditor)
        } label: {
            card("새 프로젝트", icon: "plus", prominent: true)
        }
        Button(action: openProjects) {
            card("이전 프로젝트", icon: "clock.arrow.circlepath")
        }
        .buttonStyle(.plain)
        Button(action: openSettings) {
            card("설정", icon: "gearshape")
        }
        .buttonStyle(.plain)
    }

    private func card(_ title: String, icon: String, prominent: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            Image(systemName: icon)
                .font(.system(size: 24, weight: .medium))
                .frame(width: 48, height: 48)
                .background(prominent ? .black.opacity(0.1) : EditorPalette.accent.opacity(0.15),
                            in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            Text(title).font(.headline)
        }
        .foregroundStyle(prominent ? Color.black : Color.primary)
        .frame(minWidth: 158, maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(prominent ? EditorPalette.accent : EditorPalette.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(EditorPalette.line).allowsHitTesting(false) }
        .contentShape(RoundedRectangle(cornerRadius: 16))
    }
}
