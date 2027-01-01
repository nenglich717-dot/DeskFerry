import Foundation
import CryptoKit

// No HAL calls or Keychain. Route changes exist only in this mock.
@MainActor private final class MemoryInput: InputRouteBackend {
    var value = "Test-USB"
    var writes = [String]()
    var change: (@MainActor @Sendable () -> Void)?
    func current() -> String? { value }
    func eligible(_ name: String) -> Bool { true }
    func select(_ name: String, ifCurrent old: String) -> Bool {
        precondition(value == old)
        writes.append(name)
        value = name
        return true
    }
    func observe(_ block: @escaping @MainActor @Sendable () -> Void) -> (() -> Void)? {
        change = block
        return { [weak self] in self?.change = nil }
    }
    func afterSettle(_ check: @escaping @MainActor @Sendable () -> Void) {}
}

@MainActor private final class InProcess: DriverSink {
    let encoder: DriverPacket
    var reject = false
    init(_ url: URL) throws { encoder = try DriverPacket(file: url) }
    func prepare() throws { _ = try submit(nil) }
    func submit(_ pcm: Data?) throws -> Bool {
        let packet = try encoder.signed(pcm)
        if reject || TestReceive(packet as CFData) != 0 { throw DriverFailure("test failure") }
        return pcm != nil
    }
    func close() {}
}

@main @MainActor
struct DriverFlow {
    static func read() -> [Float] {
        var data = [Float](repeating: .nan, count: 480)
        TestRead(&data)
        return data
    }
    static func hop(_ bytes: Data, _ index: UInt16) throws -> Data {
        var input = BLEWire.Assembly()
        var output: BLEWire.Packet?
        for part in try BLEWire.split(id: index, op: 3, payload: bytes, mtu: 182) {
            output = try input.feed(part)
        }
        guard let output, output.id == index, output.op == 3 else { throw MicError.invalid }
        return output.payload
    }
    static func main() async throws {
        TestOpen(CommandLine.arguments[1])
        defer { TestClose() }
        let sink = try InProcess(URL(fileURLWithPath: CommandLine.arguments[2]))
        let route = MemoryInput()
        let bridge = AudioBridge(sink: sink, route: InputSwitch(backend: route), grace: .milliseconds(35))
        var failures = 0
        bridge.onFailure = { _ in failures += 1 }
        try bridge.start()
        let secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let session = MicSession()
        try session.use(secret)
        var packets = 0, responseID: UInt16 = 0
        session.onFlush = { bridge.flush(closed: session.streamClosed, gap: session.live) }
        session.onAudio = {
            precondition(bridge.push($0))
            packets += 1
        }
        let sender = WatchLink(load: { SavedPair(host: BLEWire.host, secret: secret) },
                               save: { _ in preconditionFailure() }, remove: { preconditionFailure() },
                               bluetoothPost: { path, data in
            precondition(path == "stream")
            responseID += 1
            let request = Request(path: "/v1/stream", body: try hop(data, responseID))
            return try hop(session.receive(request), responseID)
        })
        sender.setForeground(true)
        for _ in 0..<100 where !sender.standbyReady { try await Task.sleep(for: .milliseconds(5)) }
        precondition(sender.standbyReady && route.writes.isEmpty && read().allSatisfy { $0 == 0 })
        sender.start()
        let pcm = (0..<1920).map { Int16(4096 * sin(2 * Double.pi * 500 * Double($0) / 16000)) }
            .withUnsafeBytes { Data($0) }
        for i in 1...12 {
            sender.send(pcm)
            for _ in 0..<100 where packets < i { try await Task.sleep(for: .milliseconds(5)) }
            precondition(packets == i && sender.online && session.live)
            precondition(route.value == InputSwitch.deviceUID && route.writes.count == 1)
            // 120 ms at 48 kHz = twelve 480-sample buffers. Expect 60 cycles.
            let wave = (0..<12).flatMap { _ in read() }
            let cycles = zip(wave, wave.dropFirst()).filter { $0 <= 0 && $1 > 0 }.count
            precondition((57...63).contains(cycles) && wave.allSatisfy { $0.isFinite && abs($0) < 0.3 })
        }
        sender.stop()
        for _ in 0..<100 where session.live { try await Task.sleep(for: .milliseconds(5)) }
        sender.setForeground(false)
        precondition(!session.live && route.writes == [InputSwitch.deviceUID, "Test-USB"])
        precondition(read().allSatisfy { $0 == 0 } && failures == 0)
        print("OK · 12/12 synthetic 500 Hz frames via WatchLink → simulated BLE → MicSession → signed driver → 69120 samples, standby/stop restore")
        precondition(bridge.push(pcm))
        bridge.flush(closed: false, gap: true)
        precondition(read().allSatisfy { $0 == 0 } && route.value == InputSwitch.deviceUID)
        bridge.flush(closed: false, gap: false)
        precondition(bridge.push(pcm))
        try await Task.sleep(for: .milliseconds(80))
        precondition(route.writes.count == 3 && route.value == InputSwitch.deviceUID)
        bridge.flush(closed: false, gap: false)
        try await Task.sleep(for: .milliseconds(80))
        precondition(route.value == "Test-USB" && route.writes.count == 4)
        precondition(bridge.push(pcm))
        sink.reject = true
        precondition(!bridge.push(pcm) && failures == 1 && route.value == "Test-USB")
        bridge.stop()
        print("OK · gap silence, rapid reconnect, sustained timeout, failed delivery, simulated default input restoration")
    }
}
