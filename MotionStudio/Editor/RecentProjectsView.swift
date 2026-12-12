import SwiftUI

struct RecentProjectsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: EditorModel
    let onOpened: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section("최근 프로젝트") {
                    if model.projects.isEmpty {
                        Text("가져온 영상의 편집 기록이 여기에 표시됩니다.").foregroundStyle(.secondary)
                    }
                    ForEach(model.projects) { project in
                        Button {
                            dismiss()
                            Task { if await model.openProject(project) { onOpened() } }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "film")
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(project.name).foregroundStyle(.primary)
                                    Text(project.updatedAt.formatted(.dateTime.month().day().hour().minute()))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if project.id == model.currentProject?.id { Image(systemName: "checkmark") }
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
                                Label(revision.date.formatted(.dateTime.month().day().hour().minute().second()),
                                      systemImage: "clock.arrow.circlepath")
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
        }
    }
}
