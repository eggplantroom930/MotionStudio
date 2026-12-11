import CoreGraphics

enum SelectionComponent: CaseIterable, Identifiable, Hashable {
    case horizontalPosition, verticalPosition, width, height

    var id: Self { self }

    var title: String {
        switch self {
        case .horizontalPosition: "가로 위치"
        case .verticalPosition: "세로 위치"
        case .width: "너비"
        case .height: "높이"
        }
    }

    func value(in rect: CGRect) -> CGFloat {
        switch self {
        case .horizontalPosition: rect.midX
        case .verticalPosition: rect.midY
        case .width: rect.width
        case .height: rect.height
        }
    }

    func setting(_ value: CGFloat, in rect: CGRect) -> CGRect {
        var size = rect.size
        var center = CGPoint(x: rect.midX, y: rect.midY)
        switch self {
        case .horizontalPosition: center.x = value
        case .verticalPosition: center.y = value
        case .width: size.width = min(1, max(0.005, value))
        case .height: size.height = min(1, max(0.005, value))
        }
        return CGRect(
            x: min(1 - size.width, max(0, center.x - size.width / 2)),
            y: min(1 - size.height, max(0, center.y - size.height / 2)),
            width: size.width, height: size.height
        )
    }
}
