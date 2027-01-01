import Foundation

// In-memory only. No microphone, network, installed credentials or Core Audio.
@main
struct StreamTests {
    private static func rejects<T>(_ action: @autoclosure () throws -> T,
                                   file: StaticString = #fileID, line: UInt = #line) {
        do { _ = try action() }
        catch { return }
        preconditionFailure("应当拒绝该请求", file: file, line: line)
    }

    private static func pairing() throws -> (Wire.Keys, Wire.Keys) {
        let watch = Handshake()
        var window = ApprovalWindow()
        let peer = try window.begin(watch.commitment)
        rejects(try window.begin(watch.commitment))
        let local = try watch.pair(with: peer, as: .watch)
        rejects(try window.reveal(Handshake().publicKey))
        precondition(window.pair == nil)
        try window.reveal(watch.publicKey)
        rejects(try window.reveal(watch.publicKey))
        guard let remote = window.pair else { preconditionFailure("配对未完成") }
        precondition(local.code == remote.code && local.code.count == 6 && local.code.allSatisfy(\.isNumber))
        precondition(local.secret == remote.secret && local.secret.count == 32)
        return try (Wire.Keys(local.secret), Wire.Keys(remote.secret))
    }

    private static func envelope() throws {
        let (watch, mac) = try pairing()
        let frame = Wire.Frame(kind: .sound, id: UUID(), stream: UUID(), index: 7,
                               pcm: Data(repeating: 0xA5, count: 6400))
        let wire = try watch.seal(frame, from: .watch)
        let request = try mac.read(wire, from: .watch)
        precondition(request.kind == .sound && request.pcm == frame.pcm && request.stream == frame.stream)
        let reply = try mac.seal(request.reply(), from: .mac)
        let result = try watch.read(reply, from: .mac)
        precondition(result.kind == .ack && result.id == frame.id && result.index == frame.index)
        rejects(try mac.read(reply, from: .watch))
        rejects(try watch.read(wire, from: .mac))
        var damaged = wire
        damaged[damaged.startIndex] ^= 1
        rejects(try mac.read(damaged, from: .watch))
        rejects(try mac.read(Data(count: Wire.maxBytes + 1), from: .watch))
        var late = frame
        late.timestamp -= 30
        rejects(try mac.read(watch.seal(late, from: .watch), from: .watch))
        print("OK · 配对确认、双向收发、方向校验、损坏、超长和过期消息")
    }

    private static func streaming() throws {
        var gate = StreamGate()
        let id = UUID()
        let pcm = Data([0, 0x80, 0xFF, 0x7F])
        var clock: TimeInterval = 100
        func send(_ frame: Wire.Frame) throws -> StreamGate.Outcome {
            try gate.receive(frame, now: clock, uptime: clock)
        }
        func start(_ session: UUID) throws -> UUID {
            let out = try send(.init(kind: .open, id: session, timestamp: clock))
            precondition(out.flush && out.sound == nil && !gate.live && out.response.kind == .ack)
            guard let token = out.response.stream else { preconditionFailure("缺少会话令牌") }
            return token
        }
        func audio(_ token: UUID, _ seq: UInt64, session: UUID = id) -> Wire.Frame {
            .init(kind: .sound, id: session, stream: token, index: seq, timestamp: clock, pcm: pcm)
        }
        let first = try start(id)
        let pending = audio(first, 1)
        let data = try send(pending)
        precondition(data.sound == pcm && !data.flush && gate.live)
        let duplicate = try send(pending)
        precondition(duplicate.sound == nil && !duplicate.flush)
        let gap = try send(audio(first, 3))
        let reordered = try send(audio(first, 2))
        precondition(gap.flush && gap.sound == pcm && reordered.sound == nil)
        var old = audio(first, 4)
        old.timestamp -= Wire.maximumAge + 0.1
        let delayed = try send(old)
        precondition(delayed.sound == nil)
        for length in [0, 1, 3, 6402] {
            var invalid = audio(first, 4)
            invalid.pcm = Data(count: length)
            rejects(try send(invalid))
        }

        // Even an otherwise valid, fresh frame cannot unmute a timed-out stream.
        clock += Wire.silenceAfter + 0.1
        let stale = try send(audio(first, 4))
        precondition(stale.flush && stale.sound == nil && stale.response.kind == .retry && !gate.live)
        let second = try start(id)
        precondition(first != second)
        let previous = try send(audio(first, 5))
        precondition(previous.sound == nil && !gate.live)
        let resumed = try send(audio(second, 1))
        precondition(resumed.sound == pcm && gate.live)
        let stopped = try send(.init(kind: .stop, id: id, timestamp: clock))
        precondition(stopped.flush && !gate.live && gate.id == nil)
        clock += 0.1
        let afterStop = try send(audio(second, 2))
        precondition(afterStop.sound == nil && afterStop.response.kind == .retry && !gate.live)
        rejects(try start(id))

        let next = UUID()
        let third = try start(next)
        let current = try send(audio(third, 1, session: next))
        let oldStop = try send(.init(kind: .stop, id: id, timestamp: clock))
        precondition(current.sound == pcm && !oldStop.flush && gate.live && gate.id == next)
        // The timer path must mute even if a force-quit sends no stop packet.
        precondition(!gate.expire(at: clock + Wire.silenceAfter / 2))
        clock += Wire.silenceAfter + 0.1
        precondition(gate.expire(at: clock) && !gate.live)
        precondition(!gate.expire(at: clock))
        print("OK · PCM、乱序与重复、丢包清空、超时静音、重连、主动停止、模拟强退与旧流隔离")
    }

    static func main() throws {
        try envelope()
        try streaming()
    }
}
