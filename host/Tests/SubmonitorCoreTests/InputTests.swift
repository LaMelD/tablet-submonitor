import CoreGraphics
import Foundation
import SubmonitorCore
import XCTest

/// 탭 → 호스트 입력 메시지. 이 바이트 배열은 Android InputProtocolTest에도 똑같이 들어간다. 좌표는 화면 대비 비율(0~1).
let pointerBytes: [UInt8] = [0x10, 0, 0, 0, 8, 0x3F, 0, 0, 0, 0x3E, 0x80, 0, 0]
let buttonBytes: [UInt8] = [0x11, 0, 0, 0, 10, 1, 1, 0x3F, 0, 0, 0, 0x3E, 0x80, 0, 0]
let scrollBytes: [UInt8] = [0x12, 0, 0, 0, 8, 0, 0, 0, 0, 0xBE, 0, 0, 0]
let authBytes: [UInt8] = [0x1F, 0, 0, 0, 3, 0x61, 0x62, 0x63] // 토큰 "abc"

final class InputTests: XCTestCase {
    func testDecodesGoldenBytesAcrossChunks() throws {
        var d = InputDecoder()
        let all = Data(pointerBytes + buttonBytes + scrollBytes)
        var got: [InputMessage] = []
        got += try d.append(all.prefix(7))   // 메시지 중간에서 끊겨 와도
        got += try d.append(all.dropFirst(7))
        XCTAssertEqual(got, [.pointer(x: 0.5, y: 0.25), .button(right: true, down: true, x: 0.5, y: 0.25), .scroll(dx: 0, dy: -0.125)])
    }

    func testDecodesAuthToken() throws {
        var d = InputDecoder()
        XCTAssertEqual(try d.append(Data(authBytes)), [.auth(token: "abc")])
    }

    // 보안: 탭의 다른 앱이나 맥의 다른 프로세스가 접속해도 토큰을 모르면 입력을 넣을 수 없다
    func testInputGateRequiresTokenFirst() {
        var gate = InputGate(token: "secret")
        XCTAssertFalse(gate.accept(.pointer(x: 0.5, y: 0.5)), "인증 전 입력은 버린다")
        XCTAssertFalse(gate.accept(.auth(token: "wrong")))
        XCTAssertTrue(gate.isClosed, "틀린 토큰이면 연결을 끊는다")
        var ok = InputGate(token: "secret")
        XCTAssertFalse(ok.accept(.auth(token: "secret")), "인증 메시지 자체는 넘기지 않는다")
        XCTAssertFalse(ok.isClosed)
        XCTAssertTrue(ok.isAuthenticated, "인증된 연결만 지금 연결로 올린다")
        XCTAssertTrue(ok.accept(.pointer(x: 0.5, y: 0.5)))
        XCTAssertFalse(ok.accept(.unknown(type: 0x7F)), "인증 뒤 모르는 메시지는 무시")
        XCTAssertFalse(ok.isClosed)
    }

    // 보안: 인증 전에 모르는 메시지로 연결을 붙잡아 두지 못하게 바로 끊는다
    func testUnknownBeforeAuthCloses() {
        var gate = InputGate(token: "secret")
        XCTAssertFalse(gate.accept(.unknown(type: 0x7F)))
        XCTAssertTrue(gate.isClosed)
    }

    func testReportsUnknownTypeAndRejectsHugeLength() throws {
        var d = InputDecoder()
        XCTAssertEqual(try d.append(Data([0x7F, 0, 0, 0, 2, 9, 9] + pointerBytes)), [.unknown(type: 0x7F), .pointer(x: 0.5, y: 0.25)])
        var bad = InputDecoder()
        XCTAssertThrowsError(try bad.append(Data([0x10, 0x7F, 0xFF, 0xFF, 0xFF])))
    }

    // 가상 디스플레이가 메인 화면 오른쪽(1512, 0)에 있을 때
    private let bounds = CGRect(x: 1512, y: 0, width: 1480, height: 924)

    func testTapIsClickAtDisplayPoint() {
        var m = TouchMouse()
        XCTAssertEqual(m.handle(.pointer(x: 0.5, y: 0.25), in: bounds, now: 0), [.move(CGPoint(x: 1512 + 740, y: 231))])
        XCTAssertEqual(m.handle(.button(right: false, down: true, x: 0.5, y: 0.25), in: bounds, now: 0.1), [.leftDown(CGPoint(x: 2252, y: 231), clicks: 1)])
        XCTAssertEqual(m.handle(.button(right: false, down: false, x: 0.5, y: 0.25), in: bounds, now: 0.15), [.leftUp(CGPoint(x: 2252, y: 231), clicks: 1)])
    }

    // 맥 앱은 클릭 횟수가 2여야 더블클릭으로 본다
    func testQuickSecondTapIsDoubleClickButSlowOrFarIsNot() {
        var m = TouchMouse()
        _ = m.handle(.button(right: false, down: true, x: 0.5, y: 0.5), in: bounds, now: 0)
        _ = m.handle(.button(right: false, down: false, x: 0.5, y: 0.5), in: bounds, now: 0.05)
        XCTAssertEqual(m.handle(.button(right: false, down: true, x: 0.50390625, y: 0.5), in: bounds, now: 0.3), [.leftDown(CGPoint(x: 1512 + 745.78125, y: 462), clicks: 2)])
        _ = m.handle(.button(right: false, down: false, x: 0.50390625, y: 0.5), in: bounds, now: 0.35)
        XCTAssertEqual(m.handle(.button(right: false, down: true, x: 0.50390625, y: 0.5), in: bounds, now: 2), [.leftDown(CGPoint(x: 1512 + 745.78125, y: 462), clicks: 1)])
        _ = m.handle(.button(right: false, down: false, x: 0.50390625, y: 0.5), in: bounds, now: 2.05)
        XCTAssertEqual(m.handle(.button(right: false, down: true, x: 0.875, y: 0.5), in: bounds, now: 2.2), [.leftDown(CGPoint(x: 1512 + 1295, y: 462), clicks: 1)])
    }

    func testMoveWhileLeftDownIsDrag() {
        var m = TouchMouse()
        _ = m.handle(.button(right: false, down: true, x: 0, y: 0), in: bounds, now: 0)
        XCTAssertEqual(m.handle(.pointer(x: 0.5, y: 0.5), in: bounds, now: 0.1), [.leftDrag(CGPoint(x: 2252, y: 462))])
    }

    func testRightClickAndScroll() {
        var m = TouchMouse()
        XCTAssertEqual(m.handle(.button(right: true, down: true, x: 0.5, y: 0.5), in: bounds, now: 0), [.rightDown(CGPoint(x: 2252, y: 462))])
        XCTAssertEqual(m.handle(.button(right: true, down: false, x: 0.5, y: 0.5), in: bounds, now: 0.1), [.rightUp(CGPoint(x: 2252, y: 462))])
        // 손가락이 위로(dy<0) 움직이면 내용도 위로 따라간다(아래쪽 내용이 보인다) = 휠 값 음수
        XCTAssertEqual(m.handle(.scroll(dx: 0.1, dy: -0.125), in: bounds, now: 0.2), [.scroll(dx: 148, dy: -116)])
    }

    // 보안: 아주 큰 스크롤 값이 정수 변환에서 호스트를 죽이면 안 된다
    func testHugeScrollIsDropped() {
        var m = TouchMouse()
        XCTAssertEqual(m.handle(.scroll(dx: 1e30, dy: 0), in: bounds, now: 0), [])
        XCTAssertEqual(m.handle(.scroll(dx: 0, dy: -3), in: bounds, now: 0), [])
    }

    // 잘못되거나 화면 밖 좌표가 와도 가상 디스플레이 안에만 찍는다
    func testClampsToDisplay() {
        var m = TouchMouse()
        XCTAssertEqual(m.handle(.pointer(x: 1.5, y: -1), in: bounds, now: 0), [.move(CGPoint(x: 1512 + 1479, y: 0))])
        XCTAssertEqual(m.handle(.pointer(x: .nan, y: 0.5), in: bounds, now: 0), [])
    }
}
