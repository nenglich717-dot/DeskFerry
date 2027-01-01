import Foundation

@main @MainActor
struct LocalFlow {
    static func main() async throws {
        let session = MicSession()
        var sink = Data()
        var count = 0
        session.onAudio = { sink = $0; count += 1 }
        session.onFlush = { sink.removeAll() }
        func post(_ path:String, _ data:Data, shouldFail:Bool = false) throws -> Data {
            let reply: Data
            do { reply = try session.receive(Request(path:"/v1/" + path, body:data)) }
            catch { if shouldFail { return Data() }; throw error }
            precondition(!shouldFail)
            return reply
        }
        let watch = Handshake()
        _ = try post("begin",watch.commitment,shouldFail:true)
        session.beginPairing()
        let pub = try post("begin", watch.commitment)
        let pair = try watch.pair(with:pub,as:.watch)
        _ = try post("reveal", watch.publicKey)
        precondition(pair.code == session.code)
        let keys = try Wire.Keys(pair.secret)
        let id = UUID()
        func send(_ f:Wire.Frame) throws -> Wire.Frame {
            let raw = try post("stream",keys.seal(f,from:.watch))
            let reply = try keys.read(raw,from:.mac)
            precondition(reply.id == f.id && reply.index == f.index)
            return reply
        }
        let opening = Wire.Frame(kind:.open,id:id)
        _ = try post("stream",keys.seal(opening,from:.watch),shouldFail:true)
        try session.approve { precondition(pair.secret == $0) }
        let ready = try send(Wire.Frame(kind:.ready,id:UUID()))
        precondition(ready.kind == .ack)
        let response = try send(opening)
        precondition(response.stream != nil)
        let pcm = Data((0..<3840).map { UInt8(truncatingIfNeeded: $0*13) })
        let packed = try BLEVoice.pack(pcm)
        let decoded = try BLEVoice.unpack(packed)
        func sound(_ index:UInt64) -> Wire.Frame {
            Wire.Frame(kind:.sound,id:id,stream:response.stream,index:index,pcm:packed)
        }
        for seq in 1...24 {
            let reply = try send(sound(UInt64(seq)))
            precondition(reply.kind == .ack && sink == decoded && session.live)
        }
        _ = try send(sound(18))
        precondition(count == 24)
        print("OK · 回环配对确认前拒绝，确认后逐字节核对 24 帧，乱序不播放")
        try await Task.sleep(for:.milliseconds(730))
        session.tick()
        precondition(!session.live && sink.isEmpty)
        let late = try send(sound(25))
        precondition(late.kind == .retry && count == 24)
        let restart = try send(Wire.Frame(kind:.open,id:id))
        precondition(restart.stream != response.stream)
        _ = try send(Wire.Frame(kind:.sound,id:id,stream:restart.stream,index:26,pcm:packed))
        precondition(sink == decoded && session.live)
        _ = try send(Wire.Frame(kind:.stop,id:id))
        precondition(!session.live && sink.isEmpty)
        let after = try send(Wire.Frame(kind:.sound,id:id,stream:restart.stream,index:27,pcm:packed))
        precondition(after.kind == .retry && sink.isEmpty)
        print("OK · 无停止包强退、迟到包、重新接通、主动停止、停止后丢包，无真实录音")
    }
}
