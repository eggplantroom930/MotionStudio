import SwiftUI

struct ResearchModelCatalog: View {
    private struct Group: Identifiable {
        let title: String
        let entries: [String]
        let reason: String
        var id: String { title }
    }

    private static let groups = [
        Group(title: "피사체 및 특징점 추적",
              entries: ["TAPNext", "TAPNext++", "BootsTAPNext", "LocoTrack", "AllTracker", "Track-On", "Track-On 2",
                        "DELTA", "SpatialTracker", "SpatialTracker V2", "DiTracker", "PIPs++", "OmniMotion", "DINO-Tracker", "CoTracker3 Online"],
              reason: "영상 추적 상태 및 모델별 전처리의 iPad 변환·검증이 필요합니다."),
        Group(title: "분할 및 매팅",
              entries: ["SAM 2.1 Tiny", "SAM 2.1 Small", "SAM 2.1 Base+", "SAM 2.1 Large", "SAM 3", "SAM 3.1",
                        "Cutie", "XMem", "EdgeTAM", "MobileSAM", "Grounding DINO", "BiRefNet", "Robust Video Matting", "ViTMatte"],
              reason: "마스크 또는 알파 출력 규격과 영상 메모리 연동이 필요합니다. SAM 3 계열은 공식 가중치에 접근 승인과 별도 라이선스가 적용됩니다."),
        Group(title: "Optical Flow",
              entries: ["SEA-RAFT", "GMFlow", "FlowFormer", "FlowFormer++", "UniMatch", "GMA", "NeuFlow V2", "MemFlow", "VideoFlow", "WAFT"],
              reason: "공식 가중치, 연산자 호환성, 출력 벡터와 좌표의 검증이 필요합니다."),
        Group(title: "특징점 추출 및 매칭",
              entries: ["SuperPoint", "SuperGlue", "LightGlue", "ALIKED", "DISK", "LoFTR", "EfficientLoFTR",
                        "RoMa", "RoMa v2", "DKM", "MASt3R", "DINOv2", "DINOv3"],
              reason: "특징 및 매칭 규격을 연결하고, 가림 후 동일 대상 복귀를 검증해야 합니다."),
        Group(title: "깊이 및 3D",
              entries: ["Depth Anything V2 Small", "Depth Anything V2 Base", "Depth Anything V2 Large",
                        "Depth Anything V2 Giant", "Depth Anything 3", "Video Depth Anything", "Metric3D V2", "UniDepth V2",
                        "MoGe", "MoGe-2", "DUSt3R", "MASt3R", "VGGT", "StreamVGGT", "MonST3R",
                        "DROID-SLAM", "DPVO", "DPV-SLAM", "ORB-SLAM3", "MASt3R-SLAM", "COLMAP", "GLOMAP", "OpenCV SfM"],
              reason: "카메라 파라미터, 상대 깊이, 실제 거리 보정 및 재투영 결과를 검증해야 합니다. V2 Giant는 공식 표에서 가중치가 공개되지 않았습니다."),
        Group(title: "프레임 보간",
              entries: ["RIFE", "IFRNet", "FILM", "AMT", "EMA-VFI", "GMFSS", "GIMM-VFI", "VFIformer", "FLAVR"],
              reason: "장면 전환, 원본 타임스탬프와 가변 속도에 맞추는 최종 출력 검증이 필요합니다."),
        Group(title: "복원 및 노이즈 제거",
              entries: ["Real-ESRGAN", "SwinIR", "HAT", "BasicVSR++", "RealBasicVSR", "RVRT", "VRT",
                        "Real-ESRGAN Anime", "VideoGigaGAN", "MMagic 지원 모델", "Restormer", "NAFNet", "MPRNet", "DeblurGAN-v2", "HINet", "FastDVDnet"],
              reason: "분석 전용과 출력용 적용을 구분하고 원본 색과 프레임 일관성을 검증해야 합니다."),
        Group(title: "객체 검출 및 다중 추적",
              entries: ["YOLOv8", "YOLOv10", "YOLO11", "YOLO12", "RT-DETR", "RT-DETRv2", "RF-DETR", "Grounding DINO",
                        "ByteTrack", "BoT-SORT", "OC-SORT", "Deep OC-SORT", "DeepSORT"],
              reason: "감지 출력과 객체 ID의 연결 및 클래스별 성능 검증이 필요합니다.")
    ]

    var body: some View {
        List(Self.groups) { group in
            Section(group.title) {
                Text(group.reason).font(.caption).foregroundStyle(.secondary)
                ForEach(group.entries, id: \.self) { name in
                    LabeledContent(name, value: "연구 후보")
                }
            }
        }
        .navigationTitle("연구 후보 모델")
        .navigationBarTitleDisplayMode(.inline)
    }
}
