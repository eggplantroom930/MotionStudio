import Charts
import SwiftUI

struct AnalysisComparisonChart: View {
    let report: TrackingAnalysisPipeline.Report
    let seek: (Int) -> Void
    @State private var metric = Metric.x

    private enum Metric: String, CaseIterable, Identifiable {
        case x = "X 위치"
        case y = "Y 위치"
        case confidence = "신뢰도"

        var id: Self { self }

        func value(in point: TrackingAnalysisPipeline.Report.Measurement.Point) -> Double? {
            switch self {
            case .x: point.x
            case .y: point.y
            case .confidence: point.confidence.map { Double($0) * 100 }
            }
        }
    }

    var body: some View {
        if report.measurements.contains(where: { $0.points?.isEmpty == false }) {
            Picker("비교 그래프", selection: $metric) {
                ForEach(Metric.allCases) { Text($0.rawValue).tag($0) }
            }
            Chart(report.measurements) { measured in
                ForEach(measured.points ?? []) { point in
                    if let value = metric.value(in: point) {
                        PointMark(x: .value("원본 프레임", Double(point.frame + 1)), y: .value(metric.rawValue, value))
                            .foregroundStyle(by: .value("모델", measured.engine.title))
                            .symbolSize(14)
                    }
                }
            }
            .frame(height: 170)
            .chartYAxisLabel(metric == .confidence ? "%" : "원본 px")
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    if let plotFrame = proxy.plotFrame {
                        let plot = geometry[plotFrame]
                        Color.clear.contentShape(Rectangle())
                            .onTapGesture { location in
                                guard plot.contains(location),
                                      let frame = proxy.value(atX: location.x - plot.minX, as: Double.self) else { return }
                                let indices = report.measurements.flatMap { $0.points ?? [] }.map(\.frame)
                                if let nearest = indices.min(by: { abs(Double($0 + 1) - frame) < abs(Double($1 + 1) - frame) }) {
                                    seek(nearest)
                                }
                            }
                    }
                }
            }
        }
    }
}
