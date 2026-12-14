import AVFoundation

struct MediaTimestamp: Codable, Equatable {
    let value: Int64
    let timescale: Int32
    let epoch: Int64

    var time: CMTime { CMTime(value: value, timescale: timescale, flags: .valid, epoch: epoch) }

    init(_ time: CMTime) {
        value = time.value
        timescale = time.timescale
        epoch = time.epoch
    }
}

struct VideoMetadata: Codable, Equatable {
    let fileName: String
    let width: Int
    let height: Int
    let displayWidth: Int
    let displayHeight: Int
    let durationSeconds: Double
    let nominalFrameRate: Double?
    let codec: String
    let bitsPerComponent: Int?
    let colorPrimaries: String?
    let transferFunction: String?
    let yCbCrMatrix: String?
    let hasAudio: Bool
    var isHDR: Bool? = nil
}

struct VideoClip {
    let asset: AVURLAsset
    let track: AVAssetTrack
    let source: MediaImport.StagedVideo
    let metadata: VideoMetadata
    let geometry: VideoGeometry
    let frames: FrameIndex
    let videoRange: CMTimeRange
}

enum MediaError: LocalizedError {
    case noVideo
    case multipleVideoTracks
    case unreadable
    case noPresentationFrames
    case duplicatePresentationTime
    case invalidFrameTiming
    case unsupportedGeometry
    case readerFailed
    case frameUnavailable
    case analysisBufferUnavailable
    case insufficientStorage
    case photoVideoUnavailable

    var errorDescription: String? {
        switch self {
        case .noVideo: "이 파일에 영상 트랙이 없습니다."
        case .multipleVideoTracks: "V1에서는 영상 트랙이 하나인 파일을 열 수 있습니다."
        case .unreadable: "이 기기에서 영상의 형식이나 코덱을 읽을 수 없습니다."
        case .noPresentationFrames: "영상 트랙에 표시할 프레임이 없습니다."
        case .duplicatePresentationTime: "영상 트랙에 같은 표시 시각을 가진 프레임이 있습니다."
        case .invalidFrameTiming: "영상의 표시 시각 또는 길이를 읽을 수 없습니다."
        case .unsupportedGeometry: "영상 프레임 크기 또는 방향을 이 버전에서 처리할 수 없습니다."
        case .readerFailed: "프레임을 읽는 중 디코더가 중단되었습니다."
        case .frameUnavailable: "선택한 타임스탬프의 프레임을 확인할 수 없습니다."
        case .analysisBufferUnavailable: "추적용 프레임 버퍼를 할당할 수 없습니다."
        case .insufficientStorage: "작업용 영상 사본을 저장할 공간이 부족합니다."
        case .photoVideoUnavailable: "사진 앱에서 선택한 영상을 가져올 수 없습니다."
        }
    }
}
