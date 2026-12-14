import AppKit
import CoreGraphics
import Foundation
import SubmonitorCore

/// 사용자 전용 유닉스 소켓($TMPDIR)으로 커서 메시지를 보낸다. 클라이언트는 하나만, 새 연결이 오면 이전 연결을 닫는다.
final class CursorServer {
    var onConnect: (() -> Void)?
    /// 탭이 보낸 터치 입력(읽기 스레드에서 불린다)
    var onInput: ((InputMessage) -> Void)?
    private let listenFD: Int32
    private var client: Int32 = -1
    private let queue = DispatchQueue(label: "submonitor.cursor")

    private let inputToken: String
    private let generationLock = NSLock()
    private var generation = 0 // 지금 연결 번호. 옛 연결의 읽기 스레드는 입력을 넘기지 않는다
    private var pending: [PendingConnection] = [] // generationLock. 인증을 기다리는 연결(오래된 순)
    private static let maxPendingAuth = 4
    private static let authDeadline: TimeInterval = 3

    init(socketPath: String, inputToken: String) throws {
        self.inputToken = inputToken
        listenFD = try listenUnixSocket(path: socketPath)
        Thread { [weak self] in self?.acceptLoop() }.start()
    }

    func send(_ message: CursorMessage) {
        let data = message.encoded()
        queue.async {
            guard self.client >= 0 else { return }
            // ponytail: 블로킹 쓰기. 탭이 읽기를 멈추면 이 큐가 밀린다. 커서 메시지는 작아서 소켓 버퍼로 충분하다.
            let ok = data.withUnsafeBytes { buf -> Bool in
                var off = 0
                while off < buf.count {
                    let n = write(self.client, buf.baseAddress! + off, buf.count - off)
                    if n <= 0 { return false }
                    off += n
                }
                return true
            }
            if !ok { close(self.client); self.client = -1 }
        }
    }

    private func acceptLoop() {
        while true {
            let fd = accept(listenFD, nil, nil)
            guard fd >= 0 else { continue }
            let conn = PendingConnection(fd: fd)
            // 인증 대기는 maxPendingAuth개까지. 넘치면 새 접속을 거절하지 않고 가장 오래 기다린 것을 끊는다
            // (거절하면 자리를 채워 둔 쪽이 정상 탭의 재접속을 막을 수 있다. 탭은 접속하자마자 토큰을 보낸다)
            let evicted = generationLock.withLock { () -> PendingConnection? in
                pending.append(conn)
                return pending.count > Self.maxPendingAuth ? pending.removeFirst() : nil
            }
            evicted?.kick()
            // 읽기마다가 아니라 접속부터 전체 시간: 감시 타이머가 인증 안 된 연결을 끊는다
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.authDeadline) { conn.kick() }
            Thread { [weak self] in self?.serve(conn) }.start()
        }
    }

    /// 연결 하나. 접속 후 authDeadline 안에 맞는 토큰을 보낸 연결만 지금 연결로 올린다(그 전에는 기존 연결을 건드리지 않는다).
    /// 그 뒤로는 탭 입력을 읽어 넘긴다. 새 연결로 바뀌거나 끊기거나 잘못된 데이터면 끝난다.
    private func serve(_ conn: PendingConnection) {
        let fd = conn.fd
        defer {
            conn.finish()
            generationLock.withLock { pending.removeAll { $0 === conn } }
            close(fd)
        }
        var gate = InputGate(token: inputToken)
        var decoder = InputDecoder()
        var buf = [UInt8](repeating: 0, count: 4096)
        var gen = 0 // 0 = 아직 인증 전
        while true {
            let n = read(fd, &buf, buf.count)
            guard n > 0, let messages = try? decoder.append(Data(buf[0..<n])) else { return }
            for m in messages {
                if gen != 0, !generationLock.withLock({ generation == gen }) { return } // 새 연결로 바뀌었다
                let pass = gate.accept(m)
                if gate.isClosed { shutdown(fd, SHUT_RDWR); return }
                if gen == 0, gate.isAuthenticated {
                    conn.finish() // 감시 타이머·밀어내기 대상에서 뺀다
                    generationLock.withLock { pending.removeAll { $0 === conn } }
                    gen = promote(fd)
                    continue
                }
                if pass { onInput?(m) }
            }
        }
    }

    /// 인증된 연결을 지금 연결로 올린다. 쓰기용 fd는 따로 dup해 큐가 관리한다.
    private func promote(_ fd: Int32) -> Int {
        let gen = generationLock.withLock { generation += 1; return generation }
        let writeFD = dup(fd)
        queue.async {
            // 이전 연결은 읽기 쪽 fd도 있어 close만으로는 안 끊긴다. 탭이 바로 알아채게 소켓 자체를 끊는다
            if self.client >= 0 { shutdown(self.client, SHUT_RDWR); close(self.client) }
            self.client = writeFD
            self.onConnect?()
        }
        return gen
    }
}

/// 인증을 기다리는 연결. 감시 타이머나 밀어내기가 끊을 때, 이미 인증됐거나 닫힌 fd(번호가 재사용됐을 수 있다)는 건드리지 않는다.
private final class PendingConnection {
    let fd: Int32
    private let lock = NSLock()
    private var done = false

    init(fd: Int32) { self.fd = fd }

    /// 아직 인증 전이면 소켓을 끊는다(막혀 있는 read가 깨어나 끝난다).
    func kick() { lock.withLock { if !done { shutdown(fd, SHUT_RDWR) } } }

    /// 인증됐거나 곧 닫는다. 이후 kick은 아무것도 하지 않는다.
    func finish() { lock.withLock { done = true } }
}

/// 커서 좌표(4ms마다)와 모양(50ms마다)을 살펴 바뀐 것만 보낸다. 메인 큐에서 돈다.
final class CursorTracker {
    private let displayID: CGDirectDisplayID
    private let server: CursorServer
    private var timers: [DispatchSourceTimer] = []
    private var lastPosition: (x: Float, y: Float, visible: Bool)?
    private var lastShape: CursorMessage?

    init(displayID: CGDirectDisplayID, server: CursorServer) {
        self.displayID = displayID
        self.server = server
    }

    func start() {
        server.onConnect = { [weak self] in DispatchQueue.main.async { self?.sendInitialState() } }
        timers = [every(.milliseconds(4)) { [weak self] in self?.pollPosition() },
                  every(.milliseconds(50)) { [weak self] in self?.pollShape() }]
    }

    private func every(_ interval: DispatchTimeInterval, _ handler: @escaping () -> Void) -> DispatchSourceTimer {
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(1))
        t.setEventHandler(handler: handler)
        t.resume()
        return t
    }

    private func sendInitialState() {
        let b = CGDisplayBounds(displayID)
        server.send(.display(width: Float(b.width), height: Float(b.height)))
        if let shape = lastShape { server.send(shape) }
        if let p = lastPosition { server.send(.position(x: p.x, y: p.y, visible: p.visible)) }
    }

    private func pollPosition() {
        guard let location = CGEvent(source: nil)?.location else { return }
        let p = cursorPosition(global: location, displayBounds: CGDisplayBounds(displayID))
        if let last = lastPosition, last == p { return }
        lastPosition = p
        server.send(.position(x: p.x, y: p.y, visible: p.visible))
    }

    private func pollShape() {
        let cursor = NSCursor.currentSystem ?? NSCursor.arrow
        guard let cg = cursor.image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return }
        let size = cursor.image.size
        let shape = CursorMessage.shape(hotX: Float(cursor.hotSpot.x), hotY: Float(cursor.hotSpot.y),
                                        width: Float(size.width), height: Float(size.height), png: png)
        if shape == lastShape { return }
        lastShape = shape
        server.send(shape)
    }
}
