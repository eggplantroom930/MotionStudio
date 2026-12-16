import CryptoKit
import Foundation

enum OptionalTrackingModels {
    struct Package {
        let bytes: Int64
        let sha256: String
        let checkpoint: URL
        let updates: Int
    }

    static func package(for engine: CinematicTracker) -> Package? {
        switch engine {
        case .raftSmall:
            Package(bytes: 4_256_773, sha256: "3b384701d7dd3f94cc1d726e4496f1b8b72bfc1806d0d57f6f9125c7dc5a2e58",
                    checkpoint: URL(string: "https://download.pytorch.org/models/raft_small_C_T_V1-ad48884c.pth")!, updates: 12)
        case .raftLarge:
            Package(bytes: 21_470_844, sha256: "5cd1e6b1169512e9af95f0f9ecc22e7d728927e1f7d7b828cce8e191e3ce6591",
                    checkpoint: URL(string: "https://download.pytorch.org/models/raft_large_C_T_SKHT_V2-ff5fadd5.pth")!, updates: 16)
        default: nil
        }
    }

    static func installedURL(for engine: CinematicTracker) -> URL? {
        guard let url = destination(for: engine), FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    static func install(_ source: URL, for engine: CinematicTracker) throws {
        guard let package = package(for: engine), let url = destination(for: engine) else { throw InstallError.invalidPackage }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let attributes = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard attributes.isRegularFile == true, attributes.fileSize.map(Int64.init) == package.bytes else {
            throw InstallError.invalidPackage
        }
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let staged = directory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staged) }
        try FileManager.default.copyItem(at: source, to: staged)
        let file = try FileHandle(forReadingFrom: staged)
        defer { try? file.close() }
        var hash = SHA256()
        var bytes: Int64 = 0
        while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            bytes += Int64(chunk.count)
            guard bytes <= package.bytes else { throw InstallError.invalidPackage }
            hash.update(data: chunk)
        }
        guard bytes == package.bytes,
              hash.finalize().map({ String(format: "%02x", $0) }).joined() == package.sha256 else {
            throw InstallError.invalidPackage
        }
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: staged)
        } else {
            try FileManager.default.moveItem(at: staged, to: url)
        }
    }

    static func remove(_ engine: CinematicTracker) throws {
        if let url = installedURL(for: engine) { try FileManager.default.removeItem(at: url) }
    }

    private static func destination(for engine: CinematicTracker) -> URL? {
        guard package(for: engine) != nil, let name = engine.modelName else { return nil }
        return URL.applicationSupportDirectory.appendingPathComponent("MotionStudio/TrackingModels/v1", isDirectory: true)
            .appendingPathComponent(name + ".onnx")
    }

    private enum InstallError: LocalizedError {
        case invalidPackage
        var errorDescription: String? { "모델 크기 또는 SHA-256이 등록된 ONNX 파일과 일치하지 않습니다." }
    }
}
