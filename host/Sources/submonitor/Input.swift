import AppKit
import ApplicationServices
import CoreGraphics
import SubmonitorCore

/// 탭 터치를 맥 마우스 이벤트로 넣는다. 메인 큐에서만 부른다. 이벤트를 넣으려면 손쉬운 사용 권한이 필요하다(없으면 조용히 무시된다).
final class InputInjector {
    private let displayID: CGDirectDisplayID
    private var mouse = TouchMouse(doubleClickInterval: NSEvent.doubleClickInterval)

    init(displayID: CGDirectDisplayID) { self.displayID = displayID }

    func handle(_ m: InputMessage) {
        let now = ProcessInfo.processInfo.systemUptime
        for action in mouse.handle(m, in: CGDisplayBounds(displayID), now: now) { post(action) }
    }

    private func post(_ a: MouseAction) {
        func mouseEvent(_ type: CGEventType, _ p: CGPoint, _ button: CGMouseButton, clicks: Int = 1) -> CGEvent? {
            let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: button)
            e?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
            return e
        }
        let event: CGEvent?
        switch a {
        case let .move(p): event = mouseEvent(.mouseMoved, p, .left)
        case let .leftDown(p, clicks): event = mouseEvent(.leftMouseDown, p, .left, clicks: clicks)
        case let .leftDrag(p): event = mouseEvent(.leftMouseDragged, p, .left)
        case let .leftUp(p, clicks): event = mouseEvent(.leftMouseUp, p, .left, clicks: clicks)
        case let .rightDown(p): event = mouseEvent(.rightMouseDown, p, .right)
        case let .rightUp(p): event = mouseEvent(.rightMouseUp, p, .right)
        case let .scroll(dx, dy):
            event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)
        }
        event?.post(tap: .cghidEventTap)
    }
}

/// 손쉬운 사용 권한이 있는지. 없으면 macOS가 설정 창을 띄우도록 요청한다.
func hasAccessibilityPermission() -> Bool {
    AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
}
