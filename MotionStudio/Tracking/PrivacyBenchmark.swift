import AVFoundation
import CoreImage
import Darwin

enum PrivacyBenchmark {
    struct Result: Identifiable {
        let model: String
        let resolution: String
        let load: Double
        let first: Double
        let mean: Double
        let p95: Double
        let elapsed: Double
        let maximumSampledBytes: UInt64
        let thermal: ProcessInfo.ThermalState
        let estimate: Double?
        var id: String { model + resolution }

        var summary: String {
            let speed = 1 / max(0.0001, mean)
            var text = "로딩 \(Int(load * 1000)) ms · 첫 추론 \(Int(first * 1000)) ms · 평균 \(Int(mean * 1000)) ms · P95 \(Int(p95 * 1000)) ms · \(speed.formatted(.number.precision(.fractionLength(1)))) fps"
            let space = ByteCountFormatter.string(fromByteCount: Int64(clamping: maximumSampledBytes), countStyle: .memory)
            let states = ["정상", "주의", "심각", "위험"]
            let state = states.indices.contains(thermal.rawValue) ? states[thermal.rawValue] : "미확인"
            text += "\n경과 \(elapsed.formatted(.number.precision(.fractionLength(2))))초 · 관측 프로세스 메모리 최대 \(space) · 발열 \(state)"
            if let estimate { text += "\n전체 프레임 연속 감지 예상 \(Int(estimate))초" }
            return text
        }
    }

    static func run(_ model: PrivacyModel, resolution: CGSize, clip: VideoClip?, frame: Int) async throws -> Result {
        let start = ProcessInfo.processInfo.systemUptime
        let detector = try PrivacyDetector(model: model)
        let load = ProcessInfo.processInfo.systemUptime - start
        let frames = clip?.frames.timestamps
        let index = min(max(frame, 0), max(0, (frames?.count ?? 1) - 1))
        let reader = try clip.map { try VideoDecoder(asset: $0.asset, track: $0.track, start: $0.frames.timestamps[index]) }
        let size = clip?.geometry.displaySize ?? resolution
        let solid = CIImage(color: CIColor(red: 0.35, green: 0.42, blue: 0.49)).cropped(to: CGRect(origin: .zero, size: size))
        let settings = PrivacyAnalysis()
        var times: [Double] = []
        var peak = footprint()
        for _ in 0..<8 {
            try Task.checkCancellation()
            let time: Double? = try autoreleasepool {
                let image: CIImage
                if let reader, let clip {
                    guard let sample = try reader.next() else { return nil }
                    image = CIImage(cvPixelBuffer: sample.pixels).oriented(clip.geometry.exifOrientation)
                } else { image = solid }
                let began = ProcessInfo.processInfo.systemUptime
                _ = try detector.detect(in: image, settings: settings)
                return ProcessInfo.processInfo.systemUptime - began
            }
            guard let time else { break }
            times.append(time)
            peak = max(peak, footprint())
        }
        guard let first = times.first else { throw MediaError.frameUnavailable }
        let steady = times.count > 1 ? Array(times.dropFirst()) : times
        let mean = steady.reduce(0, +) / Double(steady.count)
        let p95 = steady.sorted()[max(0, Int(ceil(Double(steady.count) * 0.95)) - 1)]
        return Result(model: model.title, resolution: "\(Int(size.width)) × \(Int(size.height))", load: load, first: first,
                      mean: mean, p95: p95, elapsed: ProcessInfo.processInfo.systemUptime - start, maximumSampledBytes: peak,
                      thermal: ProcessInfo.processInfo.thermalState, estimate: frames.map { mean * Double($0.count) })
    }

    private static func footprint() -> UInt64 {
        var information = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let code = withUnsafeMutablePointer(to: &information) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return code == KERN_SUCCESS ? information.phys_footprint : 0
    }
}
