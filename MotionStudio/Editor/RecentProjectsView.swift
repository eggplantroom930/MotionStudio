import SwiftUI

struct RecentProjectsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: EditorModel
    let onOpened: () -> Void
    @State private var previewProject: RecentProject?
    @State private var renaming: RecentProject?
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                Section("최근 프로젝트") {
                    if model.projects.isEmpty {
                        Text("가져온 영상의 편집 기록이 여기에 표시됩니다.").foregroundStyle(.secondary)
                    }
                    ForEach(model.projects) { project in
                        HStack(spacing: 13) {
                            Button { previewProject = project } label: {
                                ProjectThumbnail(project: project)
                                    .overlay {
                                        Image(systemName: "play.circle.fill").font(.title2)
                                            .foregroundStyle(.white, .black.opacity(0.5))
                                    }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(project.name) 미리보기")
                            Button {
                                dismiss()
                                Task { if await model.openProject(project) { onOpened() } }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(project.name).font(.headline).foregroundStyle(.primary).lineLimit(2)
                                    dateLabel(project.updatedAt)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Menu {
                                Button("이름 변경", systemImage: "pencil") {
                                    newName = project.name
                                    renaming = project
                                }
                            } label: {
                                Label("프로젝트 옵션", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                            }
                        }
                    }
                }
                if let project = model.currentProject, project.revisions.count > 1 {
                    Section("현재 프로젝트의 이전 편집") {
                        ForEach(Array(project.revisions.dropFirst())) { revision in
                            Button {
                                dismiss()
                                Task { if await model.openProject(project, revision: revision.id) { onOpened() } }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "clock.arrow.circlepath")
                                    dateLabel(revision.date, seconds: true)
                                }
                            }
                            .accessibilityHint("이 시점의 편집을 복원합니다.")
                        }
                    }
                }
            }
            .disabled(model.isBusy)
            .navigationTitle("프로젝트 기록")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("완료") { dismiss() } } }
            .task { await model.reloadProjects() }
            .sheet(item: $previewProject) { ProjectPreview(project: $0) }
            .alert("프로젝트 이름", isPresented: Binding(
                get: { renaming != nil }, set: { if !$0 { renaming = nil } }
            ), presenting: renaming) { project in
                TextField("이름", text: $newName)
                Button("저장") { Task { await model.renameProject(project, to: newName) } }
                Button("취소", role: .cancel) { }
            }
        }
    }

    private func dateLabel(_ date: Date, seconds: Bool = false) -> some View {
        let clock = seconds ? date.formatted(.dateTime.hour().minute().second()) : date.formatted(.dateTime.hour().minute())
        return HStack(spacing: 7) {
            Text(date.formatted(.dateTime.year().month().day()))
                .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
            Text(clock).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
