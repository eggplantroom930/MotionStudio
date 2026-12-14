import Photos
import Foundation

enum PhotoLibrarySave {
    enum SaveError: LocalizedError {
        case noPermission

        var errorDescription: String? {
            switch self {
            case .noPermission: "설정의 MotionStudio 사진 권한에서 사진 추가를 허용하세요."
            }
        }
    }

    static func authorize() async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw SaveError.noPermission }
    }

    static func save(_ url: URL, type: PHAssetResourceType) async throws {
        try await save([url], type: type)
    }

    static func save(_ urls: [URL], type: PHAssetResourceType) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            for url in urls {
                PHAssetCreationRequest.forAsset().addResource(with: type, fileURL: url, options: nil)
            }
        }
    }
}
