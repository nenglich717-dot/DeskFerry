import Foundation

// In-memory transport. The only injected seams are the two radio hops and
// credential storage. No Bluetooth manager, socket, microphone or audio device.
@main @MainActor
struct BLEFlow {
    static func roundTrip(_ data: Data, id: UInt16, op: UInt8, mtu: Int) throws -> BLEWire.Packet {
        let parts = try BLEWire.split(id: id, op: op, payload: data, mtu: mtu)
        precondition(!parts.isEmpty && parts.allSatisfy { $0.count <= min(mtu, 512) })
        var stream = BLEWire.Assembly()
        for fragment in parts.dropLast() {
            let partial = try stream.feed(fragment)
            precondition(partial == nil)
        }
        guard let result = try stream.feed(parts.last!) else { throw MicError.invalid }
        precondition(result.id == id && result.op == op && result.payload == data)
        return result
    }

    static func reject(_ attempt: () throws -> Void) throws {
        do { try attempt(); preconditionFailure("Malformed packet accepted") }
        catch MicError.invalid { return }
    }

    static func framing() throws {
        let full = Data((0..<2048).map { UInt8(truncatingIfNeeded: $0) })
        for mtu in [20, 182, 244, 512, 517] {
            _ = try roundTrip(full, id: .max, op: 3, mtu: mtu)
            _ = try roundTrip(Data(), id: 0, op: 255, mtu: mtu)
            let parts = try BLEWire.split(id: 8, op: 3, payload: full, mtu: mtu)
            var stream = BLEWire.Assembly()
            try reject { _ = try stream.feed(parts[1]) }
            try reject { _ = try stream.feed(parts[0]); _ = try stream.feed(parts[2]) }
            for index in [0, 2, 4, 6] {
                var damaged = parts[1]
                damaged[index] ^= 1
                try reject { _ = try stream.feed(parts[0]); _ = try stream.feed(damaged) }
            }
            try reject { _ = try stream.feed(Data(parts[0].prefix(6))) }
            try reject { _ = try stream.feed(Data(repeating: 0, count: 513)) }
            // Abandon an in-flight frame for a fresh request with a new ID.
            _ = try stream.feed(parts[0])
            let next = try BLEWire.split(id: 9, op: 1, payload: Data([42]), mtu: mtu)
            let recovered = try stream.feed(next[0])
            precondition(recovered?.id == 9 && recovered?.payload == Data([42]))
        }
        try reject { _ = try BLEWire.split(id: 1, op: 1, payload: full, mtu: 7) }
        try reject { _ = try BLEWire.split(id: 1, op: 3, payload: full + Data([0]), mtu: 182) }
        try reject { _ = try BLEWire.split(id: 1, op: 255, payload: full, mtu: 182) }
        print("OK · BLE 分片重组、拒绝响应、乱序、损坏、越界和未完包替换")
    }

    static func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw MicError.offline }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    static func standby(_ pair: SavedPair, sample: Data) async throws {
        let mac = MicSession()
        try mac.use(pair.secret)
        let keys = try Wire.Keys(pair.secret)
        var requests = [Wire.Frame.Kind]()
        var audio = 0, flushes = 0, ready = 0
        var unavailable = false, waiting = false, cancelled = false
        mac.onAudio = { _ in audio += 1 }
        mac.onFlush = { flushes += 1 }
        mac.onStandby = { ready += 1 }

        func client(_ stored: SavedPair?) -> WatchLink {
            WatchLink(load: { stored }, save: { _ in preconditionFailure("Unexpected pairing") }, remove: {},
                bluetoothPost: { path, body in
                    precondition(path == "stream" && stored?.host == BLEWire.host)
                    let frame = try keys.read(body, from: .watch)
                    requests.append(frame.kind)
                    let id = UInt16(requests.count)
                    if frame.kind == .ready {
                        precondition(frame.pcm == nil && frame.stream == nil)
                        if unavailable {
                            if !waiting { waiting = true; throw MicError.offline }
                            do { try await Task.sleep(for: .seconds(20)) }
                            catch is CancellationError { cancelled = true; throw CancellationError() }
                        }
                        // Keep the call in flight while duplicate foreground events arrive.
                        try await Task.sleep(for: .milliseconds(80))
                    }
                    let input = try roundTrip(body, id: id, op: 3, mtu: 182)
                    let before = mac.live
                    let beforeReady = ready
                    let reply = try mac.receive(Request(path: "/v1/stream", body: input.payload))
                    if frame.kind == .ready {
                        let ack = try keys.read(reply, from: .mac)
                        precondition(ack.kind == .ack && ack.id == frame.id && mac.live == before)
                        precondition(ready == beforeReady + (before ? 0 : 1))
                    } else {
                        precondition(ready == beforeReady)
                    }
                    return try roundTrip(reply, id: id, op: 3, mtu: 20).payload
                })
        }

        let unpaired = client(nil)
        let legacy = client(SavedPair(host: "legacy", secret: pair.secret))
        precondition(!legacy.paired && !unpaired.paired)
        unpaired.setForeground(true)
        legacy.setForeground(true)
        let watch = client(pair)
        precondition(!watch.standbyReady && !watch.online)
        watch.setForeground(true)
        try await wait { !requests.isEmpty }
        for _ in 0..<4 { watch.setForeground(true) }
        try await wait { watch.standbyReady }
        precondition(requests == [.ready] && ready == 1 && !watch.online)
        precondition(!unpaired.standbyReady && !legacy.standbyReady && !mac.live && audio == 0 && flushes == 0)
        unpaired.setForeground(false)
        legacy.setForeground(false)

        watch.start()
        watch.send(sample)
        try await wait { mac.live && watch.online && audio == 1 }
        watch.setForeground(false)
        watch.setForeground(true)
        watch.send(sample)
        try await wait { audio == 2 }
        precondition(!watch.standbyReady && mac.live && watch.online && flushes == 1)
        precondition(requests == [.ready, .open, .sound, .sound])
        watch.stop()
        try await wait { !mac.live && !watch.online && watch.standbyReady && ready >= 2 }
        watch.send(sample)
        watch.setForeground(false)
        watch.setForeground(true)
        try await wait { watch.standbyReady }
        try await Task.sleep(for: .milliseconds(120))
        precondition(requests.dropFirst(4).filter { $0 != .ready } == [.stop])
        precondition(!mac.live && !watch.online && audio == 2 && flushes == 2)
        watch.setForeground(false)

        // First call fails offline, the next hangs until the app leaves the foreground.
        let retry = client(pair)
        unavailable = true
        let baseline = requests.count
        retry.setForeground(true)
        try await wait { requests.count >= baseline + 2 }
        precondition(!retry.standbyReady && !retry.online)
        retry.setForeground(false)
        try await wait { cancelled }
        unavailable = false
        retry.setForeground(true)
        try await wait { retry.standbyReady }
        retry.setForeground(false)
        precondition(requests.dropFirst(baseline).allSatisfy { $0 == .ready })
        precondition(!mac.live && audio == 2 && flushes == 2)
        print("OK · 前台自动准备不收音、重复事件不重入、录音不中断、停止后保持静音、掉线重试和取消")
    }

    // A single paired peer is reused throughout. Faults occur after the link
    // has connected, so none of them should require another user start.
    static func recovery(_ pair: SavedPair, sample: Data) async throws {
        enum Fault { case none, retry, delayed, lost, holdSound, holdOpen }
        let mac = MicSession()
        try mac.use(pair.secret)
        let keys = try Wire.Keys(pair.secret)
        let expected = try BLEVoice.unpack(BLEVoice.pack(sample))
        let stale = Data(repeating: 0, count: sample.count)
        var fault = Fault.none
        var pending: CheckedContinuation<Void, Never>?
        var opens = 0, sounds = 0, received = 0, stops = 0
        var current: UUID?
        var original: UUID?
        var delayStarted = false
        mac.onAudio = { data in
            precondition(data == expected, "Replayed old speech")
            received += 1
        }
        let watch = WatchLink(load: { pair }, save: { _ in preconditionFailure() }, remove: {},
            bluetoothPost: { path, body in
                let frame = try keys.read(body, from: .watch)
                precondition(path == "stream")
                if original == nil { original = frame.id }
                precondition(frame.id == original)
                let reply: Data
                switch frame.kind {
                case .open:
                    opens += 1
                    reply = try mac.receive(Request(path: "/v1/stream", body: body))
                    let issued = try keys.read(reply, from: .mac).stream
                    precondition(issued != nil && issued != current)
                    current = issued
                    if fault == .holdOpen {
                        fault = .none
                        await withCheckedContinuation { pending = $0 }
                    }
                case .sound:
                    precondition(frame.stream == current)
                    sounds += 1
                    let mode = fault
                    fault = .none
                    if mode == .retry { return try keys.seal(frame.reply(.retry), from: .mac) }
                    reply = try mac.receive(Request(path: "/v1/stream", body: body))
                    if mode == .lost { throw MicError.offline } // accepted, ACK lost
                    if mode == .holdSound { await withCheckedContinuation { pending = $0 } }
                    if mode == .delayed {
                        delayStarted = true
                        try await Task.sleep(for: .milliseconds(800))
                        mac.tick()
                        precondition(!mac.live)
                    }
                case .stop:
                    stops += 1
                    reply = try mac.receive(Request(path: "/v1/stream", body: body))
                default: preconditionFailure("Unexpected standby or pairing")
                }
                return reply
            })
        watch.start()
        watch.send(sample)
        try await wait { watch.online && mac.live }
        precondition(opens == 1 && received == 1)

        for issue in [Fault.retry, .lost, .delayed, .holdSound] {
            let previous = (opens, sounds, received)
            let beforeFault = ProcessInfo.processInfo.systemUptime
            fault = issue
            watch.send(sample)
            if issue == .delayed {
                try await wait { delayStarted }
                try await Task.sleep(for: .milliseconds(650))
                watch.send(stale)
            }
            if issue == .holdSound {
                try await wait { pending != nil }
                watch.bluetoothDisconnected()
                precondition(!watch.online && watch.status == "正在重连…")
                watch.send(stale)
                pending?.resume()
                pending = nil
            }
            // Recovery must start without a second sound or a hardware reconnect.
            try await wait { opens == previous.0 + 1 }
            precondition(!watch.online && !mac.live && stops == 0 && sounds == previous.1 + 1)
            precondition(received == previous.2 + (issue == .retry ? 0 : 1))
            // A queued capture callback from before recovery must also be dropped.
            watch.send(stale, capturedAt: beforeFault)
            watch.send(sample)
            try await wait { watch.online && mac.live }
            precondition(sounds == previous.1 + 2 && opens == previous.0 + 1)
        }
        // Lose the link between two packets. Ignore a delayed open ACK after stop.
        fault = .holdOpen
        let beforeStop = sounds
        watch.bluetoothDisconnected()
        precondition(!watch.online)
        try await wait { pending != nil }
        watch.send(stale)
        watch.stop()
        try await wait { stops == 1 }
        pending?.resume()
        pending = nil
        watch.send(sample)
        try await Task.sleep(for: .milliseconds(150))
        precondition(!watch.online && !mac.live && stops == 1 && opens == 6 && sounds == beforeStop)
        print("OK · 单次重试、丢回执、800 ms 迟到、断线和过时回执、重连时停止，复用同一模拟连接且不补发旧音频")
    }

    static func main() async throws {
        try framing()
        let mac = MicSession()
        var probes = [UInt64]()
        var probeID: UUID?
        var audio = [Data]()
        var flushes = 0
        var saved: SavedPair?
        var approved: Data?
        var sequence: UInt16 = 0
        var blocked = false
        var failedPosts = 0
        mac.onAudio = { audio.append($0) }
        mac.onFlush = { flushes += 1 }
        mac.onProbe = { [unowned mac] id, index in
            if probeID == nil { probeID = id }
            precondition(id == probeID && !mac.live && audio.isEmpty)
            probes.append(index)
        }
        let watch = WatchLink(load: { saved }, save: { saved = $0 }, remove: { saved = nil },
            bluetoothPost: { path, body in
                guard let op = ["begin": UInt8(1), "reveal": 2, "stream": 3][path] else { throw MicError.invalid }
                if blocked { failedPosts += 1; throw MicError.offline }
                sequence &+= 1
                let mtu = sequence.isMultiple(of: 2) ? 20 : 182
                let request = try roundTrip(body, id: sequence, op: op, mtu: mtu)
                let input = Request(path: "/v1/" + path, body: request.payload)
                let response = try mac.receive(input)
                return try roundTrip(response, id: request.id, op: request.op, mtu: mtu).payload
            })
        mac.beginPairing()
        watch.pair(host: BLEWire.host)
        try await wait { watch.code != nil && mac.code != nil }
        precondition(watch.code == mac.code && watch.code?.count == 6 && !mac.paired && !watch.paired)
        try mac.approve { approved = $0 }
        try await wait { watch.paired }
        precondition(watch.isBluetooth && saved?.secret == approved && approved != nil)
        print("OK · BLE 回环握手、双端核对及内存配对")

        watch.testBluetooth()
        precondition(watch.testing)
        watch.start() // must not compete with a silent test
        try await wait { !watch.testing }
        precondition(watch.testResult.hasPrefix("30/30") && probes == Array(1...30))
        precondition(!watch.online && !mac.live && audio.isEmpty && flushes == 0)
        print("OK · 30/30 无声探测，未开麦，未送入音频通道")

        let sample = Data((0..<3840).map { UInt8(truncatingIfNeeded: $0 / 16) })
        let expected = try BLEVoice.unpack(BLEVoice.pack(sample))
        precondition(expected.count == 3840 && expected.contains { $0 != 0 })
        watch.start()
        watch.send(sample)
        try await wait { watch.online && mac.live && audio.count == 1 }
        precondition(audio == [expected] && flushes == 1)
        watch.stop()
        try await wait { !mac.live && !watch.online && flushes == 2 }
        watch.send(sample)
        try await Task.sleep(for: .milliseconds(150))
        precondition(audio.count == 1 && !mac.live)
        print("OK · 3840 字节合成帧、蓝牙编解码、关麦清空、停止后不收音")

        // Keep capturing through a simulated radio loss. The Mac has no stop
        // signal, so its timer must flush. Only fresh frames may arrive later.
        let signal = (1...12).map { Data(repeating: UInt8($0), count: 3840) }
        let decoded = try signal.map { try BLEVoice.unpack(BLEVoice.pack($0)) }
        watch.start()
        for packet in signal {
            watch.send(packet)
            try await Task.sleep(for: .milliseconds(120))
        }
        try await wait { audio.count == 1 + signal.count && watch.online && mac.live }
        precondition(audio == [expected] + decoded)
        let beforeLoss = audio.count
        let beforeFlush = flushes
        blocked = true
        for _ in 0..<8 {
            watch.send(signal[0])
            try await Task.sleep(for: .milliseconds(120))
            mac.tick()
        }
        precondition(failedPosts >= 2 && !watch.online && !mac.live)
        precondition(audio.count == beforeLoss && flushes == beforeFlush + 1)
        try await Task.sleep(for: .milliseconds(550)) // expire all queued frames
        blocked = false
        for _ in 0..<40 {
            watch.send(sample)
            try await Task.sleep(for: .milliseconds(120))
            if watch.online && mac.live { break }
        }
        precondition(watch.online && mac.live && audio.count > beforeLoss)
        precondition(audio.dropFirst(beforeLoss).allSatisfy { $0 == expected })
        watch.stop()
        try await wait { !watch.online && !mac.live }
        print("OK · 蓝牙连续 12 帧、模拟失联超时静音、原会话自动重连、不重放积压语音")
        guard let pair = saved else { throw MicError.invalid }
        watch.forget()
        precondition(saved == nil && !watch.paired)
        try await standby(pair, sample: sample)
        try await recovery(pair, sample: sample)
    }
}
