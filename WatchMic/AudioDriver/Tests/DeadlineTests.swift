import Foundation

// Fake wire frames only. No receiver, HAL, Keychain or radio is started.
@main @MainActor struct DeadlineTests {
    static func main() async throws {
        let session = MicSession()
        let secret = Data(repeating: 17, count: 32)
        let keys = try Wire.Keys(secret)
        try session.use(secret)
        var flushes = 0
        session.onFlush = { flushes += 1 }
        func send(_ frame: Wire.Frame) throws -> Wire.Frame {
            let request = Request(path: "/v1/stream", body: try keys.seal(frame, from: .watch))
            return try keys.read(session.receive(request), from: .mac)
        }
        precondition(session.nextCheck(lastStandby: nil) == nil)
        _ = try send(.init(kind: .ready, id: UUID()))
        let last = ProcessInfo.processInfo.systemUptime
        let expiry = session.nextCheck(lastStandby: last)!
        precondition(expiry > .seconds(12) && expiry <= .seconds(13))
        let id = UUID()
        let open = try send(.init(kind: .open, id: id))
        precondition(!session.live && !session.streamClosed)
        let first = session.nextCheck(lastStandby: last)!
        precondition(first > .milliseconds(500) && first <= .milliseconds(680))
        try await Task.sleep(for: .milliseconds(715))
        session.tick()
        precondition(!session.live && session.nextCheck(lastStandby: nil) == nil && flushes == 2)
        let data = try BLEVoice.pack(Data(repeating: 0, count: 3840))
        let late = try send(.init(kind: .sound, id: id, stream: open.stream, index: 1, pcm: data))
        precondition(late.kind == .retry && !session.live)
        let next = try send(.init(kind: .open, id: id))
        let frame = Wire.Frame(kind: .sound, id: id, stream: next.stream, index: 1, pcm: data)
        _ = try send(frame)
        precondition(session.live)
        try await Task.sleep(for: .milliseconds(100))
        let before = session.nextCheck(lastStandby: nil)!
        _ = try send(frame)
        _ = try send(.init(kind: .ready, id: UUID()))
        precondition(session.nextCheck(lastStandby: nil)! <= before)
        _ = try send(.init(kind: .stop, id: id))
        precondition(!session.live && session.streamClosed && session.nextCheck(lastStandby: nil) == nil)
        session.disconnect()
        precondition(session.paired && !session.live && session.nextCheck(lastStandby: nil) == nil)
        session.clear()
        session.beginPairing()
        let pair = session.nextCheck(lastStandby: nil)!
        precondition(pair > .seconds(88) && pair <= .seconds(90))
        session.cancelPairing()
        precondition(session.nextCheck(lastStandby: nil) == nil)
        print("OK · idle no timeout, standby expiry, open without audio, duplicate frame, stop, suspend, pairing")
    }
}
