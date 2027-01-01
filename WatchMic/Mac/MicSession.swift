import Foundation

struct Request {
    let path: String
    let body: Data
}

@MainActor final class MicSession {
    private var window: ApprovalWindow?
    private var keys: Wire.Keys?
    private var gate = StreamGate()
    var onAudio: ((Data) -> Void)?
    var onStandby: (() -> Void)?
    var onProbe: ((UUID, UInt64) -> Void)?
    var onFlush: (() -> Void)?
    var live: Bool { gate.live }
    #if DESKFERRY_HAL
    // A gap resets queued samples but must not change the user's input device.
    var streamClosed: Bool { gate.id == nil }
    func nextCheck(lastStandby: TimeInterval?) -> Duration? {
        let now = ProcessInfo.processInfo.systemUptime
        let stream = gate.expiresAt.map { Duration.seconds($0 - now) }
        let idle = lastStandby.map { Duration.seconds($0 + 13 - now) }
        return [stream, idle, window?.timeLeft].compactMap { $0 }.min()
    }
    func disconnect() {
        gate = StreamGate()
        window = nil
        onFlush?()
    }
    #endif
    var code: String? { window?.pair?.code }
    var pairing: Bool { window != nil }
    var paired: Bool { keys != nil }
    func use(_ secret: Data?) throws {
        clear()
        keys = try secret.map(Wire.Keys.init)
    }
    func beginPairing() {
        guard !paired else { return }
        window = ApprovalWindow()
    }
    func cancelPairing() { window = nil }
    func approve(save: (Data) throws -> Void) throws {
        guard let w = window, w.active, let p = w.pair else { throw MicError.expired }
        let newKeys = try Wire.Keys(p.secret)
        try save(p.secret)
        keys = newKeys
        window = nil
    }
    func clear() {
        gate = StreamGate()
        keys = nil
        window = nil
        onFlush?()
    }
    func tick() {
        if window?.active == false { window = nil }
        if gate.expire(at: ProcessInfo.processInfo.systemUptime) { onFlush?() }
    }
    func receive(_ request: Request) throws -> Data {
        switch request.path {
        case "/v1/begin":
            guard let key = try window?.begin(request.body) else { throw MicError.busy }
            return key
        case "/v1/reveal":
            guard window != nil else { throw MicError.busy }
            try window?.reveal(request.body)
            return Data([1])
        case "/v1/stream":
            guard let keys else { throw MicError.invalid }
            var f = try keys.read(request.body, from: .watch)
            if f.kind == .sound || f.kind == .probe {
                guard let packed = f.pcm else { throw MicError.invalid }
                f.pcm = try BLEVoice.unpack(packed)
            }
            if f.kind == .probe {
                guard !live, (1...30).contains(f.index), f.stream != nil,
                      f.pcm == Data(repeating: 0, count: 3840) else { throw MicError.invalid }
                onProbe?(f.id, f.index)
                return try keys.seal(f.reply(), from: .mac)
            }
            let effect = try gate.receive(f, now: Date().timeIntervalSince1970, uptime: ProcessInfo.processInfo.systemUptime)
            if f.kind == .ready && !gate.live { onStandby?() }
            if effect.flush { onFlush?() }
            if let audio = effect.sound { onAudio?(audio) }
            return try keys.seal(effect.response, from: .mac)
        default: throw MicError.invalid
        }
    }
}
