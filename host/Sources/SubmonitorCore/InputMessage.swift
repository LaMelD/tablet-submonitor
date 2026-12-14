import Foundation

/// 탭 → 호스트 입력(커서 채널의 반대 방향). 형식은 CursorMessage와 같다: type u8, length u32, payload(big-endian).
/// 좌표는 가상 디스플레이 대비 비율(0~1). 탭이 터치를 해석해 마우스 동작으로 바꿔 보낸다(android TouchGestures.kt).
public enum InputMessage: Equatable {
    case pointer(x: Float, y: Float)                              // 0x10 커서 이동(버튼을 누른 채면 끌기)
    case button(right: Bool, down: Bool, x: Float, y: Float)      // 0x11
    case scroll(dx: Float, dy: Float)                             // 0x12 손가락이 움직인 양(비율)
    case auth(token: String)                                      // 0x1F 접속하자마자 보내는 세션 토큰
    case unknown(type: UInt8)                                     // 모르는 메시지(인증 전이면 연결을 끊는다)
}

public struct InputDecodeError: Error {}

/// 소켓에서 조각조각 들어오는 바이트를 메시지로 자른다. 모르는 type은 .unknown으로 알린다.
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
            case 0x1F: out.append(.auth(token: String(decoding: p, as: UTF8.self)))
            default: out.append(.unknown(type: b[0]))
            }
        }
        return out
    }
}

/// 연결 하나의 입력 문지기. 첫 메시지가 맞는 토큰이어야 이후 입력을 통과시킨다.
/// 탭의 커서 소켓 이름은 탭의 어떤 앱이든 접속할 수 있고, 맥의 같은 사용자 프로세스도 유닉스 소켓에 접속할 수 있다.
/// 토큰은 호스트가 실행마다 만들어 adb로 탭 앱에만 넘긴다.
public struct InputGate {
    private let token: String
    public private(set) var isAuthenticated = false
    public private(set) var isClosed = false

    public init(token: String) { self.token = token }

    /// 마우스로 넘길 메시지면 true. 토큰이 틀리면 isClosed가 되어 연결을 끊는다.
    public mutating func accept(_ m: InputMessage) -> Bool {
        guard !isClosed else { return false }
        if case let .auth(t) = m {
            if !isAuthenticated, constantTimeEqual(t, token) { isAuthenticated = true } else { isClosed = true }
            return false
        }
        if !isAuthenticated { isClosed = true }
        if case .unknown = m { return false }
        return isAuthenticated
    }
}

private func constantTimeEqual(_ a: String, _ b: String) -> Bool {
    let x = Array(a.utf8), y = Array(b.utf8)
    guard x.count == y.count else { return false }
    return zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
}

/// 실행마다 새로 만드는 입력 토큰(256비트, 16진수)
public func makeInputToken() -> String {
    (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
}
