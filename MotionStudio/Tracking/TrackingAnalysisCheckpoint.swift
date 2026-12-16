import CryptoKit
import Foundation

/// Stores the output of completed passes. A pass interrupted mid-inference can be rerun
/// without rerunning earlier models or storing decoded video.
struct TrackingAnalysisCheckpoint {
    private struct Key: Encodable {
        let version = 1
        let source: String
        let size: Int
        let modified: Date
        let created: Date?
        let metadata: VideoMetadata
        let selection: SubjectSelection
        let frames: ClosedRange<Int>
        let recover: Bool
        let available: [CinematicTracker]
    }

    struct Pass: Codable {
        let result: TrackingResult
        let engine: CinematicTracker
        let seconds: Double
    }

    private let directory: URL

    init(directory: URL, source: URL, metadata: VideoMetadata, selection: SubjectSelection,
         frames: ClosedRange<Int>, recover: Bool) throws {
        let values = try source.resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey])
        guard let bytes = values.fileSize, let modified = values.contentModificationDate else { throw MediaError.unreadable }
        let key = Key(source: source.path, size: bytes, modified: modified, created: values.creationDate,
                      metadata: metadata, selection: selection, frames: frames, recover: recover, available: CinematicTracker.available)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let hash = try SHA256.hash(data: encoder.encode(key)).map { String(format: "%02x", $0) }.joined()
        self.directory = directory.appendingPathComponent(hash, isDirectory: true)
    }

    func load(_ requested: CinematicTracker) -> Pass? {
        let path = url(for: requested)
        guard let data = try? Data(contentsOf: path, options: .mappedIfSafe) else { return nil }
        return try? PropertyListDecoder().decode(Pass.self, from: data)
    }

    func save(_ pass: Pass, for requested: CinematicTracker) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(pass)
        if let capacity = try directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, Int64(data.count) >= capacity { throw MediaError.insufficientStorage }
        try data.write(to: url(for: requested), options: .atomic)
    }

    private func url(for engine: CinematicTracker) -> URL {
        directory.appendingPathComponent(engine.rawValue + ".plist")
    }
}
