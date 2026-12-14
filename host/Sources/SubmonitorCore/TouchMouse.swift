import CoreGraphics
import Foundation

/// 맥에 넣을 마우스 동작. 좌표는 전역 좌표(pt).
public enum MouseAction: Equatable {
    case move(CGPoint)
    case leftDown(CGPoint, clicks: Int)
    case leftDrag(CGPoint)
    case leftUp(CGPoint, clicks: Int)
    case rightDown(CGPoint)
    case rightUp(CGPoint)
    case scroll(dx: Int32, dy: Int32) // 픽셀 단위 휠 값. 양수 dy = 위쪽 내용이 보인다
}

/// 탭 입력 메시지를 마우스 동작으로 바꾼다. 버튼 상태와 더블클릭(빠르게 가까이 두 번 누르면 클릭 횟수 2)을 기억한다.
public struct TouchMouse {
    private let doubleClickInterval: TimeInterval
    private let doubleClickDistance: CGFloat = 8
    private var leftDown = false
    private var clicks = 0
    private var lastDown: (time: TimeInterval, point: CGPoint)?

    public init(doubleClickInterval: TimeInterval = 0.5) {
        self.doubleClickInterval = doubleClickInterval
    }

    public mutating func handle(_ m: InputMessage, in display: CGRect, now: TimeInterval) -> [MouseAction] {
        switch m {
        case let .pointer(x, y):
            guard let p = point(x, y, display) else { return [] }
            return [leftDown ? .leftDrag(p) : .move(p)]
        case .auth, .unknown:
            return []
        case let .button(right, down, x, y):
            guard let p = point(x, y, display) else { return [] }
            if right { return [down ? .rightDown(p) : .rightUp(p)] }
            guard down else {
                leftDown = false
                return [.leftUp(p, clicks: max(clicks, 1))]
            }
            if let last = lastDown, now - last.time < doubleClickInterval,
               hypot(p.x - last.point.x, p.y - last.point.y) < doubleClickDistance {
                clicks += 1
            } else {
                clicks = 1
            }
            lastDown = (now, p)
            leftDown = true
            return [.leftDown(p, clicks: clicks)]
        case let .scroll(dx, dy):
            // 한 번에 화면 두 배를 넘는 값은 잘못된 입력이다(정수 변환에서 죽지 않게 버린다)
            guard dx.isFinite, dy.isFinite, abs(dx) <= 2, abs(dy) <= 2 else { return [] }
            // 내용이 손가락을 따라가게: 손가락이 아래로(dy>0) 가면 위쪽 내용이 보인다(휠 양수)
            return [.scroll(dx: Int32((Double(dx) * display.width).rounded()), dy: Int32((Double(dy) * display.height).rounded()))]
        }
    }

    /// 비율 좌표 → 가상 디스플레이 안의 전역 좌표. 화면 밖 값은 가장자리로, NaN은 버린다.
    private func point(_ x: Float, _ y: Float, _ d: CGRect) -> CGPoint? {
        guard x.isFinite, y.isFinite else { return nil }
        return CGPoint(x: d.minX + min(max(CGFloat(x) * d.width, 0), d.width - 1),
                       y: d.minY + min(max(CGFloat(y) * d.height, 0), d.height - 1))
    }
}
