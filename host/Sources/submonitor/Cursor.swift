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
            let gen = generationLock.withLock { generation += 1; return generation }
            let readFD = dup(fd) // 쓰기 쪽이 fd를 닫고 번호를 재사용해도 읽기 스레드는 제 fd를 쓴다
            if readFD >= 0 { Thread { [weak self] in self?.readLoop(readFD, generation: gen) }.start() }
            queue.async {
                // 읽기 스레드가 dup한 fd가 있어 close만으로는 연결이 안 끊긴다. 탭이 바로 알아채고 다시 접속하게 소켓 자체를 끊는다
                if self.client >= 0 { shutdown(self.client, SHUT_RDWR); close(self.client) }
                self.client = fd
                self.onConnect?()
            }
        }
    }
}

extension CursorServer {
    /// 탭 → 호스트 입력을 읽는다. 토큰이 맞는 지금 연결의 입력만 넘긴다. 끊기거나 잘못된 데이터면 끝난다.
    fileprivate func readLoop(_ fd: Int32, generation gen: Int) {
        defer { close(fd) }
        var decoder = InputDecoder()
        var gate = InputGate(token: inputToken)
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(fd, &buf, buf.count)
            guard n > 0, let messages = try? decoder.append(Data(buf[0..<n])) else { return }
            for m in messages {
                guard generationLock.withLock({ generation == gen }) else { return } // 새 연결로 바뀌었다
                if gate.accept(m) { onInput?(m) } else if gate.isClosed { shutdown(fd, SHUT_RDWR); return }
            }
        }
    }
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
