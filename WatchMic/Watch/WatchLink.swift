import Foundation
import Combine

@MainActor
final class WatchLink: ObservableObject {
    @Published private(set) var address = ""
    @Published private(set) var paired = false
    @Published private(set) var code: String?
    @Published private(set) var status = "等待配对"
    @Published private(set) var online = false
    @Published private(set) var standbyReady = false
    @Published private(set) var standbyMessage = "正在连接 Mac…"
    private var foreground = false
    private var standby: Task<Void, Never>?
    private var ending: Task<Void, Never>?
    @Published private(set) var testing = false
    @Published private(set) var pairingNow = false
    @Published private(set) var testResult = ""
    var isBluetooth: Bool { address == BLEWire.host }
    private var test: Task<Void, Never>?
    private var bluetoothPost: ((String, Data) async throws -> Data)?
    #if os(watchOS)
    private let radio = BluetoothLink()
    #endif
    var onFailure: ((String) -> Void)?
    private var keys: Wire.Keys?
    private var pairing: Task<Void, Never>?
    private var sender: Task<Void, Never>?
    private var run: UUID?
    // The same user-initiated recording can span several radio connections.
    // An ACK from an earlier connection must not make the new one look live.
    private var radioGeneration: UInt = 0
    private var acceptAudioSince: TimeInterval = 0
    private var inbox: [(created: TimeInterval, data: Data)] = []

    private let savePair: (SavedPair) throws -> Void
    private let deletePair: () throws -> Void

    init(load: () throws -> SavedPair? = Vault.load, save: @escaping (SavedPair) throws -> Void = Vault.save,
         remove: @escaping () throws -> Void = Vault.remove,
         bluetoothPost: ((String, Data) async throws -> Data)? = nil) {
        self.bluetoothPost = bluetoothPost
        savePair = save
        deletePair = remove
        do {
            if let saved = try load(), saved.host == BLEWire.host {
                keys = try Wire.Keys(saved.secret)
                address = saved.host
                paired = true
                status = "已配对"
            }
        } catch { status = MicError.keychain.rawValue }
        #if os(watchOS)
        radio.onStatus = { [weak self] message in
            guard let self, self.isBluetooth, !self.online else { return }
            self.status = message
        }
        radio.onDisconnect = { [weak self] in self?.bluetoothDisconnected() }
        self.bluetoothPost = { [radio] path, body in try await radio.post(path, body) }
        #endif
    }

    deinit {
        standby?.cancel()
        ending?.cancel()
    }

    // Only warm up an already paired BLE transport. Neither .open nor any
    // audio is allowed until a foreground tap starts MicCapture.
    func setForeground(_ active: Bool) {
        foreground = active
        #if os(watchOS)
        radio.setForeground(active)
        #endif
        if active {
            prepareStandby()
        } else {
            cancelStandby()
            releaseIdleRadio()
        }
    }

    func bluetoothDisconnected() {
        if run != nil {
            radioGeneration &+= 1
            markReconnecting()
        } else if standbyReady {
            cancelStandby()
            prepareStandby()
        }
    }

    private func markReconnecting() {
        online = false
        status = "正在重连…"
        acceptAudioSince = .infinity
        inbox.removeAll()
    }

    private func releaseIdleRadio() {
        #if os(watchOS)
        if !foreground, run == nil, ending == nil, !testing, !pairingNow, isBluetooth {
            radio.stop()
        }
        #endif
    }

    private func cancelStandby() {
        standby?.cancel()
        standby = nil
        standbyReady = false
        standbyMessage = "正在连接 Mac…"
    }

    private func prepareStandby() {
        guard foreground, paired, isBluetooth, !pairingNow, run == nil, !testing,
              ending == nil, standby == nil, let keys else { return }
        standby = Task { [weak self] in
            var retry = 1
            while !Task.isCancelled {
                let interval: Int
                do {
                    guard let self else { return }
                    let check = Wire.Frame(kind: .ready, id: UUID())
                    let response = try await self.rpc(check, host: BLEWire.host, keys: keys)
                    try Task.checkCancellation()
                    guard response.kind == .ack else { throw MicError.offline }
                    self.standbyReady = true
                    self.standbyMessage = "已连接 Mac"
                    retry = 1
                    interval = 10
                } catch {
                    guard let self, !Task.isCancelled else { return }
                    self.standbyReady = false
                    self.standbyMessage = "等待 Mac 蓝牙接收"
                    #if os(watchOS)
                    if let reason = error as? BluetoothLink.Failure,
                       [.denied, .disabled, .unsupported].contains(reason) {
                        self.standbyMessage = reason.rawValue
                    }
                    // The radio owns its retries. A failed authentication may be
                    // the wrong peer; never cache it as the paired receiver.
                    if !(error is BluetoothLink.Failure) { self.radio.stop() }
                    #endif
                    interval = retry
                    retry = min(8, retry * 2)
                }
                do { try await Task.sleep(for: .seconds(interval)) } catch { return }
            }
        }
    }

    static func pairingMessage(_ error: Error) -> String {
        if let mic = error as? MicError { return mic.rawValue }
        #if os(watchOS)
        if let issue = error as? BluetoothLink.Failure { return issue.rawValue }
        #endif
        return "蓝牙连接失败，请稍后重试"
    }

    private func post(_ path: String, _ body: Data, host: String) async throws -> Data {
        guard host == BLEWire.host, let bluetoothPost else { throw MicError.offline }
        return try await bluetoothPost(path, body)
    }
    private func rpc(_ f: Wire.Frame, host: String, keys: Wire.Keys) async throws -> Wire.Frame {
        var outgoing = f
        if let pcm = f.pcm { outgoing.pcm = try BLEVoice.pack(pcm) }
        let body = try keys.seal(outgoing, from: .watch)
        let reply: Data
        #if os(watchOS)
        let generation = radioGeneration
        if f.kind == .stop {
            reply = try await radio.postStopIfConnected(body)
        } else if f.kind == .sound || f.kind == .probe {
            guard host == BLEWire.host else { throw MicError.offline }
            reply = try await radio.post("stream", body, fast: true)
        } else {
            reply = try await post("stream", body, host: host)
        }
        #else
        reply = try await post("stream", body, host: host)
        #endif
        let decoded = try keys.read(reply, from: .mac)
        guard decoded.id == f.id, decoded.index == f.index,
              decoded.kind == .ack || decoded.kind == .retry else { throw MicError.invalid }
        #if os(watchOS)
        if !Task.isCancelled, generation == radioGeneration { radio.authenticated() }
        #endif
        return decoded
    }
    func pair(host: String) {
        guard run == nil, pairing == nil, !paired else { return }
        guard host == BLEWire.host else { status = MicError.invalid.rawValue; return }
        status = "连接 Mac…"
        pairingNow = true
        address = host
        pairing = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    code = nil
                    pairing = nil
                    pairingNow = false
                    prepareStandby()
                    releaseIdleRadio()
                }
            }
            do {
                let hand = Handshake()
                let other = try await post("begin", hand.commitment, host: host)
                let pair = try hand.pair(with: other, as: .watch)
                try Task.checkCancellation()
                status = "核对设备…"
                _ = try await post("reveal", hand.publicKey, host: host)
                try Task.checkCancellation()
                code = pair.code
                status = "在 Mac 核对数字"
                let candidate = try Wire.Keys(pair.secret)
                let deadline = ContinuousClock.now + .seconds(90)
                while ContinuousClock.now < deadline {
                    try await Task.sleep(for: .seconds(1))
                    let ready = Wire.Frame(kind: .ready, id: UUID())
                    guard let result = try? await rpc(ready, host: host, keys: candidate), result.kind == .ack else { continue }
                    try Task.checkCancellation()
                    try savePair(SavedPair(host: host, secret: pair.secret))
                    keys = candidate
                    paired = true
                    status = "已配对"
                    return
                }
                throw MicError.expired
            } catch {
                if !Task.isCancelled { status = Self.pairingMessage(error) }
            }
        }
    }
    func forget() {
        stop()
        ending?.cancel()
        ending = nil
        cancelStandby()
        test?.cancel()
        test = nil
        testing = false
        testResult = ""
        pairing?.cancel()
        pairingNow = false
        pairing = nil
        code = nil
        #if os(watchOS)
        radio.forget()
        #endif
        do { try deletePair() } catch { status = MicError.keychain.rawValue; return }
        keys = nil
        paired = false
        address = ""
        status = "等待配对"
    }
    // An authenticated, full-size transport check. Never touches MicCapture.
    func testBluetooth() {
        guard !testing, paired, isBluetooth, run == nil, ending == nil, let keys else { return }
        cancelStandby()
        testing = true
        testResult = "测试中…"
        test = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    testing = false
                    test = nil
                    prepareStandby()
                    releaseIdleRadio()
                }
            }
            let id = UUID(), token = UUID()
            let start = ProcessInfo.processInfo.systemUptime
            var delays = [Int]()
            do {
                for i in 1...30 {
                    let now = ProcessInfo.processInfo.systemUptime
                    let wait = start + Double(i-1) * 0.120 - now
                    if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
                    try Task.checkCancellation()
                    let begin = ProcessInfo.processInfo.systemUptime
                    let frame = Wire.Frame(kind: .probe, id: id, stream: token,
                                           index: UInt64(i), pcm: Data(repeating: 0, count: 3840))
                    let result = try await rpc(frame, host: BLEWire.host, keys: keys)
                    try Task.checkCancellation()
                    guard result.kind == .ack && result.stream == token else { throw MicError.invalid }
                    delays.append(Int((ProcessInfo.processInfo.systemUptime - begin) * 1000))
                    testResult = "无声测试 \(i)/30"
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                testResult = "30/30 · \(String(format: "%.1f", elapsed)) 秒\n往返中位 \(delays.sorted()[15]) ms"
            } catch {
                if !Task.isCancelled { testResult = "\(delays.count)/30 · \(Self.pairingMessage(error))" }
            }
        }
    }
    func start() {
        guard run == nil, !testing else { return }
        guard let keys, paired else { onFailure?("请先配对"); return }
        cancelStandby()
        ending?.cancel()
        ending = nil
        testResult = ""
        let id = UUID()
        run = id
        let host = address
        status = "正在接通…"
        online = false
        acceptAudioSince = 0
        inbox.removeAll()
        sender = Task { [weak self] in
            guard let self else { return }
            var token: UUID?
            var seq: UInt64 = 0
            var backoff = 0
            var generation = radioGeneration
            while !Task.isCancelled && run == id {
                if generation != radioGeneration {
                    generation = radioGeneration
                    token = nil
                }
                do {
                    if token == nil {
                        let response = try await rpc(Wire.Frame(kind: .open, id: id), host: host, keys: keys)
                        guard run == id, !Task.isCancelled else { return }
                        guard generation == radioGeneration else { throw MicError.expired }
                        guard response.kind == .ack, let issued = response.stream else { throw MicError.invalid }
                        // Preserve the initial syllable only on the first open. Never
                        // replay speech that accumulated during a failed connection.
                        if acceptAudioSince == .infinity {
                            acceptAudioSince = ProcessInfo.processInfo.systemUptime
                        }
                        token = issued
                        continue
                    }
                    let now = ProcessInfo.processInfo.systemUptime
                    inbox.removeAll { now - $0.created > 0.46 }
                    guard !inbox.isEmpty else {
                        try await Task.sleep(for: .milliseconds(10))
                        continue
                    }
                    let chunk = inbox.removeFirst()
                    seq += 1
                    let f = Wire.Frame(kind: .sound, id: id, stream: token, index: seq,
                                       timestamp: Date().timeIntervalSince1970 - (now - chunk.created), pcm: chunk.data)
                    let started = ProcessInfo.processInfo.systemUptime
                    let response = try await rpc(f, host: host, keys: keys)
                    guard run == id, !Task.isCancelled else { return }
                    guard generation == radioGeneration,
                          ProcessInfo.processInfo.systemUptime - started < Wire.silenceAfter,
                          response.kind == .ack, response.stream == token else { throw MicError.expired }
                    backoff = 0
                    if !online {
                        online = true
                        status = "已接通"
                        #if os(watchOS)
                        MicTrace.note("Mac 已确认语音流")
                        #endif
                    }
                } catch {
                    guard run == id, !Task.isCancelled else { return }
                    #if os(watchOS)
                    if backoff == 0 { MicTrace.note("语音回执异常，重新接通") }
                    #endif
                    markReconnecting()
                    token = nil
                    // Reopen on the existing transport immediately once. Repeated
                    // failures back off until a real sound frame is acknowledged.
                    if backoff > 0 {
                        do { try await Task.sleep(for: .milliseconds(backoff)) } catch { return }
                    }
                    backoff = backoff == 0 ? 120 : min(backoff * 2, 3000)
                }
            }
        }
    }
    func send(_ pcm: Data, capturedAt: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard run != nil, capturedAt >= acceptAudioSince,
              (2...6400).contains(pcm.count), pcm.count.isMultiple(of: 2) else { return }
        if inbox.count >= 3 { inbox.removeFirst() }
        inbox.append((capturedAt, pcm))
    }
    func stop() {
        let old = run
        run = nil
        sender?.cancel()
        sender = nil
        inbox.removeAll()
        online = false
        guard let old, let keys else { return }
        let host = address
        status = "已关麦"
        // Best effort. The Mac also silences on missing frames, even after
        // force-quit where this stop request may never run.
        ending = Task { [weak self] in
            guard let self, !Task.isCancelled, self.run == nil, self.paired,
                  self.address == host, !self.testing else { return }
            _ = try? await self.rpc(Wire.Frame(kind: .stop, id: old), host: host, keys: keys)
            guard !Task.isCancelled else { return }
            self.ending = nil
            self.prepareStandby()
            self.releaseIdleRadio()
        }
    }
}
