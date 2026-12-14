import CryptoKit
import Foundation

struct PrivacyModel: Identifiable, Hashable {
    enum Backend: Hashable { case ocr, visionFace, yolo, yunet }

    let id: String
    let kind: PrivacyKind
    let backend: Backend
    let level: Int
    let title: String
    var version: String
    var publisher: String
    var license: String
    var edge: Int = 0
    var file: String? = nil
    var download: URL? = nil
    var sha256: String? = nil
    var bytes: Int64 = 0

    var requiresONNX: Bool { file != nil }

    var supported: Bool {
        #if MOTIONSTUDIO_AI
        true
        #else
        !requiresONNX
        #endif
    }

    static let ocr = Self(id: "vision-ocr", kind: .plate, backend: .ocr, level: 1, title: "Apple Vision OCR",
                          version: "iPadOS 내장", publisher: "Apple", license: "시스템 프레임워크")
    static let vision = Self(id: "vision-face", kind: .face, backend: .visionFace, level: 2, title: "Apple Vision 얼굴 영역",
                             version: "iPadOS 내장", publisher: "Apple", license: "시스템 프레임워크")

    private static let plateRelease = URL(string: "https://github.com/ankandrew/open-image-models/releases/download/assets/")!

    private static func yolo(_ size: String, _ level: Int, _ edge: Int, _ bytes: Int64, _ sha256: String) -> Self {
        let file = "yolo-v9-\(size)-\(edge)-license-plates-end2end.onnx"
        return Self(id: "plate-\(size)-\(edge)", kind: .plate, backend: .yolo, level: level,
                    title: "YOLOv9-\(size.uppercased()) \(edge)", version: "f22000e · End-to-End", publisher: "Open Image Models",
                    license: "저장소 MIT · 가중치 별도 고지 없음", edge: edge, file: file, download: plateRelease.appending(path: file),
                    sha256: sha256, bytes: bytes)
    }

    static let plates: [Self] = [
        yolo("t", 1, 256, 7_751_055, "938a34ce868da69432fd5a872f24337b86e3dc8753426e16ae18163f615c2a2c"),
        yolo("t", 2, 384, 7_771_218, "888397b96d761c89db40bc9c305838e8652660f5e282c2cadebbe8d2951a77a8"),
        yolo("t", 3, 416, 7_777_518, "0469d81f176081671ca4caca1e05f94758eae2f9f659bb8a6c410216f2173fe4"),
        yolo("t", 4, 512, 7_799_480, "746fdd358ec110418775d7c9d8d07910d48b1a21471f92bf4421f6510d6daade"),
        yolo("t", 5, 640, 7_835_770, "c3c1026ca7d0585dd88084d68182dd897113712fa734ae1557ca70174440c076"),
        yolo("s", 6, 608, 28_612_350, "2b878b38d9aa07b6ddc3ea75c4ffcb39869bc5c218e0a14002f60ab2f7b0be9a"),
        ocr,
    ]

    static let yunet = Self(
        id: "yunet-2023mar", kind: .face, backend: .yunet, level: 1, title: "OpenCV YuNet",
        version: "2023mar", publisher: "OpenCV Zoo · Shiqi Yu", license: "MIT", edge: 640,
        file: "face_detection_yunet_2023mar.onnx",
        download: URL(string: "https://media.githubusercontent.com/media/opencv/opencv_zoo/48b10fa505aeb51fbd127fc60a5c660040e823b7/models/face_detection_yunet/face_detection_yunet_2023mar.onnx"),
        sha256: "8f2383e4dd3cfbb4553ea8718107fc0423210dc964f9f4280604804ed2552fa4", bytes: 232_589
    )
    static let faces = [vision, yunet]
    static let balancedPlate = plates[2]

    static func defaultModel(for kind: PrivacyKind) -> Self {
        if kind == .face { return vision }
        return balancedPlate.supported ? balancedPlate : ocr
    }

    static func selected(for kind: PrivacyKind) -> Self {
        let options = kind == .face ? faces : plates
        let saved = UserDefaults.standard.string(forKey: preference(for: kind))
        return options.first { $0.id == saved } ?? defaultModel(for: kind)
    }

    static func preference(for kind: PrivacyKind) -> String { "privacy-model-\(kind.rawValue)" }
}

enum PrivacyModelError: LocalizedError {
    case notInstalled, incompatible, invalidResponse, checksum, noSpace, noPermission
    var errorDescription: String? {
        switch self {
        case .notInstalled: "선택한 모델을 설치한 뒤 분석을 시작하세요."
        case .incompatible: "모델의 입력 또는 출력 형식이 이 추론 엔진과 호환되지 않습니다."
        case .invalidResponse: "공식 서버에서 모델 파일을 받지 못했습니다."
        case .checksum: "공식 모델의 SHA-256과 파일이 일치하지 않습니다."
        case .noSpace: "모델을 설치할 저장 공간이 부족합니다."
        case .noPermission: "현재 빌드에 필요한 ONNX Runtime이 없습니다."
        }
    }
}

enum PrivacyModelFiles {
    static let directory = URL.applicationSupportDirectory.appending(path: "PrivacyModels", directoryHint: .isDirectory)

    static func bundledURL(for model: PrivacyModel) -> URL? {
        guard let name = model.file else { return nil }
        return Bundle.main.url(forResource: name, withExtension: nil)
    }

    static func installedURL(for model: PrivacyModel) -> URL? {
        guard let name = model.file else { return nil }
        let installed = directory.appending(path: name)
        return FileManager.default.fileExists(atPath: installed.path) ? installed : bundledURL(for: model)
    }

    static func verify(_ file: URL, model: PrivacyModel) throws {
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard let size, Int64(size) == model.bytes, let expected = model.sha256 else { throw PrivacyModelError.checksum }
        let stream = try FileHandle(forReadingFrom: file)
        defer { try? stream.close() }
        var hash = SHA256()
        while let chunk = try stream.read(upToCount: 1_048_576), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == expected else { throw PrivacyModelError.checksum }
    }

    static func install(_ file: URL, model: PrivacyModel) throws {
        guard model.supported, let name = model.file else { throw PrivacyModelError.noPermission }
        try verify(file, model: model)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let available = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, available < model.bytes {
            throw PrivacyModelError.noSpace
        }
        let destination = directory.appending(path: name)
        var staging = directory.appending(path: UUID().uuidString)
        try FileManager.default.copyItem(at: file, to: staging)
        defer { try? FileManager.default.removeItem(at: staging) }
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try staging.setResourceValues(attributes)
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: staging)
        } else { try FileManager.default.moveItem(at: staging, to: destination) }
    }

    static func delete(_ model: PrivacyModel) throws {
        guard let name = model.file else { return }
        let url = directory.appending(path: name)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}
