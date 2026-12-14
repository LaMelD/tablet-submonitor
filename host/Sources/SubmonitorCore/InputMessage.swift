import Foundation

/// 탭 → 호스트 입력(커서 채널의 반대 방향). 형식은 CursorMessage와 같다: type u8, length u32, payload(big-endian).
/// 좌표는 가상 디스플레이 대비 비율(0~1). 탭이 터치를 해석해 마우스 동작으로 바꿔 보낸다(android TouchGestures.kt).
public enum InputMessage: Equatable {
    case pointer(x: Float, y: Float)                              // 0x10 커서 이동(버튼을 누른 채면 끌기)
    case button(right: Bool, down: Bool, x: Float, y: Float)      // 0x11
    case scroll(dx: Float, dy: Float)                             // 0x12 손가락이 움직인 양(비율)
}

public struct InputDecodeError: Error {}

/// 소켓에서 조각조각 들어오는 바이트를 메시지로 자른다. 모르는 type은 건너뛴다.
public struct InputDecoder {
    private static let maxPayload = 1024
    private var buffer = Data()

    public init() {}

    public mutating func append(_ data: Data) throws -> [InputMessage] {
        buffer.append(data)
        var out: [InputMessage] = []
        while buffer.count >= 5 {
            let b = [UInt8](buffer.prefix(5))
            let len = Int(b[1]) << 24 | Int(b[2]) << 16 | Int(b[3]) << 8 | Int(b[4])
            guard len <= Self.maxPayload else { throw InputDecodeError() }
            guard buffer.count >= 5 + len else { break }
            let p = [UInt8](buffer.dropFirst(5).prefix(len))
            buffer = Data(buffer.dropFirst(5 + len))
            func f(_ i: Int) -> Float { Float(bitPattern: UInt32(p[i]) << 24 | UInt32(p[i + 1]) << 16 | UInt32(p[i + 2]) << 8 | UInt32(p[i + 3])) }
            switch b[0] {
            case 0x10 where len >= 8: out.append(.pointer(x: f(0), y: f(4)))
            case 0x11 where len >= 10: out.append(.button(right: p[0] != 0, down: p[1] != 0, x: f(2), y: f(6)))
            case 0x12 where len >= 8: out.append(.scroll(dx: f(0), dy: f(4)))
            default: break
            }
        }
        return out
    }
}
