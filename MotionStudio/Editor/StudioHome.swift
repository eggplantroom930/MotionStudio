import SwiftUI

struct StudioHome: View {
    @ObservedObject var identity: StudioIdentity
    let hasOpenProject: Bool
    let isOpeningProject: Bool
    let projects: [RecentProject]
    let openPhotos: () -> Void
    let openFiles: () -> Void
    let openPhotoEditor: () -> Void
    let openProjects: () -> Void
    let openProject: (RecentProject) -> Void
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
                previousWorks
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
        Button(action: openSettings) {
            card("설정", icon: "gearshape")
        }
        .buttonStyle(.plain)
    }

    private var previousWorks: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("이전 작품").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if !projects.isEmpty { Button("전체 기록", systemImage: "clock.arrow.circlepath", action: openProjects) }
            }
            if projects.isEmpty {
                Text("저장된 프로젝트가 없습니다.").foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 168, maximum: 295), spacing: 12)], spacing: 12) {
                    ForEach(projects) { project in
                        Button { openProject(project) } label: { projectCard(project) }
                            .buttonStyle(.plain)
                            .accessibilityHint("편집 화면에서 바로 엽니다.")
                    }
                }
            }
        }
    }

    private func projectCard(_ project: RecentProject) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            GeometryReader { size in
                ProjectThumbnail(project: project, size: size.size)
            }
            .frame(height: 110)
            VStack(alignment: .leading, spacing: 4) {
                Text(project.name).font(.headline).lineLimit(1)
                Text(project.updatedAt.formatted(.dateTime.year().month().day().hour().minute()))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
        }
        .padding(6)
        .background(EditorPalette.surface, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(EditorPalette.line).allowsHitTesting(false) }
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
