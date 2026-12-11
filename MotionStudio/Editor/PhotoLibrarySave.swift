import Photos
import Foundation

enum PhotoLibrarySave {
    enum SaveError: LocalizedError {
        case noPermission
        case createFailed

        var errorDescription: String? {
            switch self {
            case .noPermission: "설정의 MotionStudio 사진 권한에서 사진 추가를 허용하세요."
            case .createFailed: "사진 앱에 새 항목을 만들 수 없습니다."
            }
        }
    }

    static func authorize() async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw SaveError.noPermission }
    }

    static func save(_ url: URL, type: PHAssetResourceType) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: type, fileURL: url, options: nil)
        }
    }
}
