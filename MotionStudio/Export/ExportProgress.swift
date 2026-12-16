import AVFoundation

struct ExportProgress: Equatable {
    enum Stage: String {
        case preparing = "준비"
        case rendering = "영상 렌더링"
        case assembling = "컷 연결"
        case verifying = "출력 검증"
        case saving = "사진 앱에 저장"
        case completed = "내보내기 완료"
    }

    let fraction: Double
    let stage: Stage

    static let initial = Self(fraction: 0, stage: .preparing)
    static let completed = Self(fraction: 1, stage: .completed)

    var percentage: Int { Int((fraction * 100).rounded(.down)) }

    func duringJob(_ index: Int, of count: Int) -> Self {
        Self(fraction: 0.99 * (Double(index) + fraction) / Double(max(1, count)),
             stage: stage == .completed ? .verifying : stage)
    }

    static func run(_ exporter: AVAssetExportSession, stage: Stage,
                    progress: @escaping @MainActor (Self) -> Void) async throws {
        await progress(.init(fraction: 0, stage: stage))
        let monitor = Task { @MainActor in
            var reported = 0.0
            while !Task.isCancelled {
                let value = Double(exporter.progress)
                if value.isFinite, value > reported {
                    reported = value
                    progress(.init(fraction: min(0.97, value * 0.97), stage: stage))
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        defer { monitor.cancel() }
        await withTaskCancellationHandler {
            await exporter.export()
        } onCancel: {
            exporter.cancelExport()
        }
        try Task.checkCancellation()
        monitor.cancel()
        await progress(.init(fraction: 0.98, stage: .verifying))
    }
}
