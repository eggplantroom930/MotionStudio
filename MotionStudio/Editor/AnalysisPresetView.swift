import SwiftUI
import UniformTypeIdentifiers

struct AnalysisPresetView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("motionstudio-tracking-pipeline-v1") private var stored = Data()
    @ObservedObject var model: EditorModel
    @State private var document: PresetDocument?
    @State private var exporting = false
    @State private var importing = false
    @State private var feedback: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("이 iPad") {
                    Button("현재 설정 저장") {
                        perform {
                            stored = try encode()
                            feedback = "저장했습니다."
                        }
                    }
                    Button("저장한 설정 불러오기") { perform { try apply(stored) } }
                        .disabled(stored.isEmpty)
                }
                Section("파일") {
                    Button("현재 설정 JSON 내보내기") {
                        perform {
                            document = PresetDocument(data: try encode())
                            exporting = true
                        }
                    }
                    Button("JSON 프리셋 가져오기") { importing = true }
                }
                if let feedback { Text(feedback).font(.caption) }
            }
            .navigationTitle("분석 프리셋")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("완료") { dismiss() } } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                perform {
                    let url = try result.get()
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 32_768 else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    try apply(Data(contentsOf: url))
                }
            }
            .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                          defaultFilename: "MotionStudio-분석") { result in
                perform { _ = try result.get(); feedback = "프리셋 파일을 내보냈습니다." }
            }
        }
    }

    private func encode() throws -> Data {
        let preset = TrackingPipelinePreset(quality: model.analysisQuality, primary: model.cinematicEngine,
            secondary: model.analysisStages, fusion: model.trackingFusion, unlimited: model.unlimitedAnalysis,
            reusePasses: model.reuseAnalysisPasses)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(preset)
    }

    private func apply(_ data: Data) throws {
        let preset = try JSONDecoder().decode(TrackingPipelinePreset.self, from: data)
        guard preset.isValid else { throw CocoaError(.fileReadCorruptFile) }
        model.analysisQuality = preset.quality
        model.cinematicEngine = preset.primary
        model.analysisStages = preset.secondary
        model.trackingFusion = preset.fusion
        model.unlimitedAnalysis = preset.unlimited
        model.reuseAnalysisPasses = preset.reusePasses
        feedback = "분석 설정을 불러왔습니다."
    }

    private func perform(_ operation: () throws -> Void) {
        do { try operation() }
        catch { feedback = error.localizedDescription }
    }

    struct PresetDocument: FileDocument {
        static let readableContentTypes: [UTType] = [.json]
        let data: Data

        init(data: Data) { self.data = data }

        init(configuration: ReadConfiguration) throws {
            guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
            self.data = data
        }

        func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
            FileWrapper(regularFileWithContents: data)
        }
    }
}
