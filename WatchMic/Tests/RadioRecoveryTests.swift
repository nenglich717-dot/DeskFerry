#if RADIO_TEST
import Foundation

// No CoreBluetooth import or real radio. Drive BluetoothLink's delegate methods
// in explicit order on the main actor, including callbacks from retired peers.
let CBConnectPeripheralOptionEnableAutoReconnect = "automaticReconnect"
let CBErrorDomain = "CBErrorDomain"
let CBATTErrorDomain = "CBATTErrorDomain"
enum CBATTError {
    enum Code: Int { case attributeNotFound = 10 }
}
enum CBError {
    enum Code: Int {
        case leGattExceededBackgroundNotificationLimit = 17
        case leGattNearBackgroundNotificationLimit = 18
    }
}
enum MicTrace {
    static var events: [String] = []
    static func note(_ message: String) { events.append(message) }
}

struct CBUUID: Equatable { let string: String }
enum CBManagerState { case unknown, poweredOn, poweredOff, unauthorized, unsupported, resetting }
enum CBPeripheralState { case disconnected, connecting, connected, disconnecting }
enum CBCharacteristicWriteType { case withoutResponse, withResponse }
enum CBCharacteristicProperties: Hashable { case writeWithoutResponse, notify, read, write }

protocol CBCentralManagerDelegate: AnyObject {
    func centralManagerDidUpdateState(_ central: CBCentralManager)
}
protocol CBPeripheralDelegate: AnyObject {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?)
}

final class CBCentralManager {
    static var instances: [CBCentralManager] = []
    static var known: [UUID: CBPeripheral] = [:]
    weak var delegate: CBCentralManagerDelegate?
    var state = CBManagerState.unknown
    var isScanning = false
    var scans = 0
    var retrieves: [UUID] = []
    var connections: [CBPeripheral] = []
    var cancellations: [CBPeripheral] = []

    init(delegate: CBCentralManagerDelegate?, queue: DispatchQueue?) {
        self.delegate = delegate
        Self.instances.append(self)
    }
    func scanForPeripherals(withServices services: [CBUUID]?) {
        precondition(services == [CBUUID(string: BLEWire.serviceID)])
        scans += 1
        isScanning = true
    }
    func stopScan() { isScanning = false }
    func retrievePeripherals(withIdentifiers ids: [UUID]) -> [CBPeripheral] {
        retrieves += ids
        return ids.compactMap { Self.known[$0] }
    }
    func connect(_ peer: CBPeripheral, options: [String: Any]? = nil) {
        precondition(options?[CBConnectPeripheralOptionEnableAutoReconnect] as? Bool == true)
        connections.append(peer)
        peer.state = .connecting
    }
    func cancelPeripheralConnection(_ peer: CBPeripheral) {
        cancellations.append(peer)
        peer.state = .disconnecting
    }
}

final class CBService {
    let uuid = CBUUID(string: BLEWire.serviceID)
    var characteristics: [CBCharacteristic]?
}
final class CBCharacteristic {
    let uuid: CBUUID
    let properties: Set<CBCharacteristicProperties>
    var isNotifying = false
    var value: Data?

    init(_ id: String, _ properties: CBCharacteristicProperties...) {
        uuid = CBUUID(string: id)
        self.properties = Set(properties)
    }
}
final class CBPeripheral {
    let identifier: UUID
    weak var delegate: CBPeripheralDelegate?
    var state = CBPeripheralState.disconnected
    var services: [CBService]?
    var canSendWriteWithoutResponse = true
    var discoveryCount = 0
    var characteristicService: CBService?
    var notificationTarget: CBCharacteristic?
    var writes: [CBCharacteristicWriteType] = []
    var reads = 0
    var sent: [BLEWire.Packet] = []
    var expectFast = false
    var pauseAfterWrites: Int?
    private var requestComplete = false
    private var assembly = BLEWire.Assembly()

    init(id: UUID = UUID()) { identifier = id }
    func discoverServices(_ ids: [CBUUID]?) {
        precondition(ids == [CBUUID(string: BLEWire.serviceID)])
        discoveryCount += 1
    }
    func discoverCharacteristics(_ ids: [CBUUID]?, for service: CBService) {
        precondition(ids?.contains(CBUUID(string: BLEWire.pullID)) == true)
        precondition(ids?.contains(CBUUID(string: BLEWire.upID)) == true)
        precondition(ids?.contains(CBUUID(string: BLEWire.downID)) == true)
        characteristicService = service
    }
    func setNotifyValue(_ enabled: Bool, for target: CBCharacteristic) {
        precondition(target.uuid == CBUUID(string: BLEWire.downID) && target.properties.contains(.notify))
        notificationTarget = enabled ? target : nil
    }
    func maximumWriteValueLength(for type: CBCharacteristicWriteType) -> Int {
        type == .withResponse ? 128 : 182
    }
    func writeValue(_ data: Data, for target: CBCharacteristic, type: CBCharacteristicWriteType) {
        precondition(state == .connected && data.count <= maximumWriteValueLength(for: type))
        precondition(services?.first?.characteristics?.contains(where: { $0 === target }) == true)
        precondition(type == .withResponse || canSendWriteWithoutResponse)
        let pull = target.uuid == CBUUID(string: BLEWire.pullID)
        if pull {
            precondition(notificationTarget == nil && target.properties.isSuperset(of: [.read, .write, .writeWithoutResponse]))
        } else {
            precondition(target.uuid == CBUUID(string: BLEWire.upID) && notificationTarget?.isNotifying == true)
        }
        let packet = try! assembly.feed(data)
        requestComplete = packet != nil
        precondition((type == .withResponse) == (pull && !expectFast && requestComplete))
        writes.append(type)
        if pauseAfterWrites == writes.count { canSendWriteWithoutResponse = false }
        if let packet { sent.append(packet) }
    }
    func readValue(for target: CBCharacteristic) {
        precondition(state == .connected && notificationTarget == nil && requestComplete)
        precondition(writes.last == (expectFast ? .withoutResponse : .withResponse))
        precondition(target.uuid == CBUUID(string: BLEWire.pullID))
        precondition(services?.first?.characteristics?.contains(where: { $0 === target }) == true)
        reads += 1
    }
}

@main
@MainActor
struct RadioRecoveryTests {
    typealias Request = Task<Data, Error>

    static func wait(_ condition: () -> Bool, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(1)
        while !condition() {
            precondition(ContinuousClock.now < deadline, "未收到模拟蓝牙事件", line: line)
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    static func request(_ link: BluetoothLink, _ marker: UInt8, fast: Bool = false) -> Request {
        Task { try await link.post("stream", Data([marker]), fast: fast) }
    }

    // There cannot be any writes while the automatic reconnect is pending.
    // Let the request enter post() on the same actor before simulating the
    // next system callback or a manual stop, without relying on a sleep.
    static func duringReconnect(_ link: BluetoothLink, _ marker: UInt8) async throws -> Request {
        var entered = false
        let task = Task { @MainActor in
            entered = true
            return try await link.post("stream", Data([marker]))
        }
        try await wait { entered }
        return task
    }

    static func expect(_ task: Request, _ failure: BluetoothLink.Failure) async throws {
        do {
            _ = try await task.value
            preconditionFailure("请求不应成功")
        } catch let error as BluetoothLink.Failure {
            precondition(error == failure)
        }
    }

    static func discover(_ link: BluetoothLink, _ central: CBCentralManager, _ peer: CBPeripheral,
                         channel: CBCharacteristic? = nil) -> CBCharacteristic {
        let discoveries = peer.discoveryCount, count = peer.sent.count
        peer.state = .connected
        peer.notificationTarget = nil
        link.centralManager(central, didConnect: peer)
        precondition(peer.discoveryCount == discoveries + 1)
        let service = CBService()
        peer.services = [service]
        link.peripheral(peer, didDiscoverServices: nil)
        precondition(peer.characteristicService === service)
        let down = CBCharacteristic(BLEWire.downID, .notify)
        service.characteristics = [CBCharacteristic(BLEWire.upID, .writeWithoutResponse), down]
        if let channel { service.characteristics?.append(channel) }
        link.peripheral(peer, didDiscoverCharacteristicsFor: service, error: nil)
        if let channel, channel.properties.isSuperset(of: [.read, .write, .writeWithoutResponse]) {
            precondition(peer.notificationTarget == nil)
            return channel
        }
        precondition(peer.notificationTarget === down && peer.sent.count == count)
        down.isNotifying = true
        link.peripheral(peer, didUpdateNotificationStateFor: down, error: nil)
        return down
    }

    static func deliver(_ link: BluetoothLink, _ peer: CBPeripheral, _ target: CBCharacteristic,
                        _ fragment: Data, error: Error? = nil) {
        target.value = fragment
        link.peripheral(peer, didUpdateValueFor: target, error: error)
    }

    static func ack(_ link: BluetoothLink, _ peer: CBPeripheral, _ marker: UInt8,
                    _ task: Request) async throws {
        guard let request = peer.sent.last, let down = peer.notificationTarget else {
            preconditionFailure("未建立订阅")
        }
        precondition(request.op == 3 && request.payload == Data([marker]))
        let response = Data([marker, 42])
        for part in try BLEWire.split(id: request.id, op: 3, payload: response, mtu: 182) {
            deliver(link, peer, down, part)
        }
        let result = try await task.value
        precondition(result == response)
        // WatchLink does this only after validating a real, sealed response.
        link.authenticated()
    }

    static func lost(_ link: BluetoothLink, _ central: CBCentralManager, _ peer: CBPeripheral,
                     automatic: Bool) {
        peer.state = automatic ? .connecting : .disconnected
        link.centralManager(central, didDisconnectPeripheral: peer, timestamp: 0,
                            isReconnecting: automatic, error: NSError(domain: CBErrorDomain, code: 7))
    }

    static func readback() async throws {
        let link = BluetoothLink(), peer = CBPeripheral()
        link.setForeground(true)
        let start = CBCentralManager.instances.count
        let keys = try Wire.Keys(Data(repeating: 12, count: 32))
        let frame = Wire.Frame(kind: .sound, id: UUID(), stream: UUID(), index: 1,
                               pcm: Data(repeating: 42, count: 768))
        let payload = try keys.seal(frame, from: .watch)
        let audio = Task { try await link.post("stream", payload) }
        try await wait { CBCentralManager.instances.count == start + 1 }
        let central = CBCentralManager.instances[start]
        central.state = .poweredOn
        link.centralManagerDidUpdateState(central)
        link.centralManager(central, didDiscover: peer, advertisementData: [:], rssi: -40)
        peer.canSendWriteWithoutResponse = false
        let old = discover(link, central, peer, channel: CBCharacteristic(BLEWire.pullID, .read, .write, .writeWithoutResponse))
        precondition(peer.writes.isEmpty && peer.notificationTarget == nil)
        peer.canSendWriteWithoutResponse = true
        link.peripheralIsReady(toSendWriteWithoutResponse: peer)
        try await wait { peer.sent.count == 1 }
        precondition(peer.writes.count > 1 && peer.reads == 0)
        let packet = peer.sent[0]
        let received = try keys.read(packet.payload, from: .watch)
        precondition(packet.op == 3 && received.kind == .sound && received.pcm == frame.pcm)
        let sealed = try keys.seal(received.reply(), from: .mac)
        let reply = try BLEWire.split(id: packet.id, op: 3, payload: sealed, mtu: 512)
        precondition(reply.count == 1)
        let stale = try BLEWire.split(id: packet.id, op: 3, payload: Data([99]), mtu: 512)[0]
        deliver(link, peer, old, stale) // cached value before the write confirmation
        link.peripheral(peer, didWriteValueFor: old, error: nil)
        link.peripheral(peer, didWriteValueFor: old, error: nil)
        precondition(peer.reads == 1)
        deliver(link, peer, old, reply[0])
        let ack = try keys.read(try await audio.value, from: .mac)
        precondition(ack.kind == .ack && ack.id == frame.id && ack.stream == frame.stream && ack.index == frame.index)
        link.authenticated()
        link.setForeground(false)
        print("OK · 新旧通道共存时优先主动读，背压后分片发送，只在末片写确认后读一次，双向验证加密数据")

        let failed = request(link, 2)
        try await wait { peer.sent.count == 2 }
        let failure = NSError(domain: CBErrorDomain, code: 7)
        link.peripheral(peer, didWriteValueFor: old, error: failure)
        try await expect(failed, .timeout)
        precondition(peer.reads == 1 && central.cancellations.isEmpty)
        let interrupted = request(link, 3)
        try await wait { peer.sent.count == 3 }
        link.peripheral(peer, didWriteValueFor: old, error: nil)
        precondition(peer.reads == 2)
        lost(link, central, peer, automatic: true)
        try await expect(interrupted, .disconnected)
        let resumed = try await duringReconnect(link, 4)
        let channel = discover(link, central, peer, channel: CBCharacteristic(BLEWire.pullID, .read, .write, .writeWithoutResponse))
        try await wait { peer.sent.count == 4 }
        precondition(peer.sent[3].payload == Data([4]) && peer.notificationTarget == nil)
        link.peripheral(peer, didWriteValueFor: old, error: failure)
        link.peripheral(peer, didWriteValueFor: channel, error: nil)
        precondition(peer.reads == 3)
        let fresh = try BLEWire.split(id: peer.sent[3].id, op: 3, payload: Data([4]), mtu: 512)[0]
        deliver(link, peer, old, fresh, error: failure)
        deliver(link, peer, channel, fresh)
        let result = try await resumed.value
        precondition(result == Data([4]) && central.connections.count == 1)
        print("OK · 写失败不读缓存、不拆链，读到一半断开后重连，忽略旧特征上的写入和读取回调")

        // Even callback errors on the SAME characteristic must stay with the
        // request that issued them, not consume the in-flight stop request.
        let reading = request(link, 5)
        try await wait { peer.sent.count == 5 }
        link.peripheral(peer, didWriteValueFor: channel, error: nil)
        let writing = request(link, 6)
        try await wait { peer.sent.count == 6 }
        let end = Wire.Frame(kind: .stop, id: frame.id, stream: frame.stream)
        let stopData = try keys.seal(end, from: .watch)
        let stop = Task { try await link.postStopIfConnected(stopData) }
        try await wait { peer.sent.count == 7 }
        guard case .failure(is CancellationError) = await reading.result,
              case .failure(is CancellationError) = await writing.result else {
            preconditionFailure("结束前的未决请求必须取消")
        }
        link.peripheral(peer, didWriteValueFor: channel, error: failure)
        precondition(peer.reads == 4)
        link.peripheral(peer, didWriteValueFor: channel, error: nil)
        precondition(peer.reads == 5)
        deliver(link, peer, channel, fresh, error: failure)
        let stopPacket = peer.sent[6]
        let stopFrame = try keys.read(stopPacket.payload, from: .watch)
        precondition(stopFrame.kind == .stop && stopFrame.id == end.id)
        let stopAck = try keys.seal(stopFrame.reply(), from: .mac)
        let stopReply = try BLEWire.split(id: stopPacket.id, op: 3, payload: stopAck, mtu: 512)[0]
        deliver(link, peer, channel, stopReply)
        let ended = try keys.read(try await stop.value, from: .mac)
        precondition(ended.kind == .ack && ended.id == end.id)
        link.stop()
        link.peripheral(peer, didWriteValueFor: channel, error: nil)
        deliver(link, peer, channel, stopReply)
        link.centralManager(central, didConnect: peer)
        precondition(peer.reads == 5 && peer.sent.count == 7 && central.cancellations.count == 1)
        precondition(central.delegate == nil && peer.delegate == nil && central.scans == 1)
        print("OK · 结束抢占同特征未完成的读写，迟到错误不干扰关麦，退出后不再读写或复连")
    }

    static func fastReadback() async throws {
        let link = BluetoothLink(), peer = CBPeripheral()
        link.setForeground(true)
        let start = CBCentralManager.instances.count
        let payload = Data(repeating: 0x32, count: 1_100)
        let audio = Task { try await link.post("stream", payload, fast: true) }
        try await wait { CBCentralManager.instances.count == start + 1 }
        let central = CBCentralManager.instances[start]
        central.state = .poweredOn
        link.centralManagerDidUpdateState(central)
        link.centralManager(central, didDiscover: peer, advertisementData: [:], rssi: -40)
        peer.expectFast = true
        peer.pauseAfterWrites = 2
        let channel = discover(link, central, peer, channel: CBCharacteristic(BLEWire.pullID, .read, .write, .writeWithoutResponse))
        precondition(peer.writes.count == 2 && peer.sent.isEmpty && peer.reads == 0)
        peer.canSendWriteWithoutResponse = true
        link.peripheralIsReady(toSendWriteWithoutResponse: peer)
        try await wait { peer.reads == 1 }
        precondition(peer.sent.count == 1 && peer.sent[0].payload == payload)
        precondition(peer.writes.allSatisfy { $0 == .withoutResponse })
        let writes = peer.writes.count
        let id = peer.sent[0].id
        let old = try BLEWire.split(id: id &- 1, op: 3, payload: Data([99]), mtu: 512)[0]
        let valid = try BLEWire.split(id: id, op: 3, payload: Data([1]), mtu: 512)[0]
        let missing = NSError(domain: CBATTErrorDomain, code: CBATTError.Code.attributeNotFound.rawValue)
        deliver(link, peer, channel, old)
        try await wait { peer.reads == 2 }
        // A cached matching value accompanying an ATT error is not a response.
        deliver(link, peer, channel, valid, error: missing)
        try await wait { peer.reads == 3 }
        deliver(link, peer, channel, valid)
        let value = try await audio.value
        precondition(value == Data([1]) && peer.writes.count == writes && peer.sent.count == 1)
        link.setForeground(false)
        print("OK · 快速通道分片途中遇背压，末片发完才读，旧编号和暂缺回执各重读一次，音频只发送一次")

        let invalid = request(link, 2, fast: true)
        try await wait { peer.reads == 4 }
        let wrongOp = try BLEWire.split(id: peer.sent[1].id, op: 2, payload: Data([2]), mtu: 512)[0]
        deliver(link, peer, channel, wrongOp)
        guard case .failure(MicError.invalid) = await invalid.result else {
            preconditionFailure("匹配编号但错误操作码的回执不能被接受")
        }
        precondition(peer.reads == 4)

        let cancelled = request(link, 3, fast: true)
        try await wait { peer.reads == 5 }
        cancelled.cancel()
        guard case .failure(is CancellationError) = await cancelled.result else {
            preconditionFailure("未取消正在读取的快速请求")
        }
        peer.expectFast = false
        let stop = Task { try await link.postStopIfConnected(Data([4])) }
        try await wait { peer.sent.count == 4 }
        precondition(peer.reads == 5 && peer.writes.last == .withResponse)
        link.peripheral(peer, didWriteValueFor: channel, error: nil)
        precondition(peer.reads == 6)
        deliver(link, peer, channel, valid, error: missing) // cancelled read, same characteristic
        let stopped = try BLEWire.split(id: peer.sent[3].id, op: 3, payload: Data([4]), mtu: 512)[0]
        deliver(link, peer, channel, stopped)
        let end = try await stop.value
        precondition(end == Data([4]) && peer.reads == 6 && peer.sent.count == 4)
        print("OK · 快速请求拒绝错误操作码，取消后迟到的缺值错误不再重读，结束仍等待写确认")

        peer.expectFast = true
        let delayed = request(link, 5, fast: true)
        try await wait { peer.reads == 7 }
        let before = peer.writes.count
        for index in 0...2 {
            try await wait { peer.reads == 7 + index }
            deliver(link, peer, channel, valid, error: index == 1 ? missing : nil)
        }
        try await expect(delayed, .timeout)
        precondition(peer.reads == 9 && peer.writes.count == before && peer.sent.count == 5)
        peer.expectFast = false
        let fallback = request(link, 6, fast: true)
        try await wait { peer.sent.count == 6 }
        precondition(peer.reads == 9 && peer.writes.last == .withResponse)
        link.peripheral(peer, didWriteValueFor: channel, error: nil)
        precondition(peer.reads == 10)
        let ack = try BLEWire.split(id: peer.sent[5].id, op: 3, payload: Data([6]), mtu: 512)[0]
        deliver(link, peer, channel, ack)
        let reply = try await fallback.value
        precondition(reply == Data([6]) && central.cancellations.isEmpty)

        lost(link, central, peer, automatic: true)
        peer.expectFast = true
        let resumed = request(link, 7, fast: true)
        let next = discover(link, central, peer, channel: CBCharacteristic(BLEWire.pullID, .read, .write, .writeWithoutResponse))
        try await wait { peer.reads == 11 }
        precondition(peer.sent.count == 7 && peer.writes.last == .withoutResponse)
        deliver(link, peer, channel, old, error: missing)
        let latest = try BLEWire.split(id: peer.sent[6].id, op: 3, payload: Data([7]), mtu: 512)[0]
        deliver(link, peer, next, latest)
        let result = try await resumed.value
        precondition(result == Data([7]) && peer.reads == 11 && central.connections.count == 1)
        link.stop()
        print("OK · 最多额外读两次，回执始终未更新只降级当前连接，系统重连后恢复快速通道")
    }

    static func main() async throws {
        let link = BluetoothLink()
        var losses = 0
        link.onDisconnect = { losses += 1 }
        link.setForeground(true)
        let initial = request(link, 1)
        try await wait { !CBCentralManager.instances.isEmpty }
        let central = CBCentralManager.instances[0]
        central.state = .poweredOn
        link.centralManagerDidUpdateState(central)
        precondition(central.isScanning)
        let first = CBPeripheral()
        link.centralManager(central, didDiscover: first, advertisementData: [:], rssi: -40)
        precondition(!central.isScanning && central.connections.first === first)
        let oldRX = discover(link, central, first)
        try await ack(link, first, 1, initial)
        link.setForeground(false)

        let interrupted = request(link, 2)
        try await wait { first.sent.count == 2 }
        lost(link, central, first, automatic: true)
        try await expect(interrupted, .disconnected)
        precondition(losses == 1 && central.delegate === link && first.delegate === link)
        let reopen = try await duringReconnect(link, 3)
        precondition(first.sent.count == 2 && central.connections.count == 1)
        let newRX = discover(link, central, first)
        try await wait { first.sent.count == 3 }
        link.peripheral(first, didUpdateNotificationStateFor: newRX, error: nil)
        precondition(oldRX !== newRX && first.sent.count == 3)
        precondition(central.connections.count == 1 && central.cancellations.isEmpty)
        // An old characteristic must not finish a current request even with a matching ID.
        let stale = try BLEWire.split(id: first.sent[2].id, op: 3, payload: Data([99]), mtu: 182)[0]
        deliver(link, first, oldRX, stale)
        try await ack(link, first, 3, reopen)
        print("OK · 系统重连保留连接对象，重新订阅且只发新请求，忽略旧特征回调")

        lost(link, central, first, automatic: false)
        let second = CBPeripheral(id: first.identifier)
        CBCentralManager.known[first.identifier] = second
        let direct = request(link, 4)
        try await wait { central.connections.count == 2 }
        precondition(central.retrieves == [first.identifier] && central.connections.last === second)
        precondition(first.delegate == nil && central.scans == 1 && losses == 2)
        lost(link, central, first, automatic: false)
        let down = discover(link, central, second, channel: CBCharacteristic(BLEWire.pullID, .read, .write))
        try await ack(link, second, 4, direct)
        precondition(losses == 2)
        print("OK · 后台断开按已认证 UUID 直连，不重扫，忽略旧设备断线")

        let delayed = request(link, 5)
        try await expect(delayed, .timeout)
        precondition(second.sent.count == 2 && central.cancellations.isEmpty && losses == 2)
        let resumed = request(link, 6, fast: true)
        try await wait { second.sent.count == 3 }
        let late = try BLEWire.split(id: second.sent[1].id, op: 3, payload: Data([5]), mtu: 182)[0]
        let data = Data(repeating: 6, count: 256)
        let current = try BLEWire.split(id: second.sent[2].id, op: 3, payload: data, mtu: 182)
        deliver(link, second, down, current[0])
        deliver(link, second, down, late)
        deliver(link, second, down, current[1])
        let reply = try await resumed.value
        precondition(reply == data && second.reads == 0)
        link.authenticated()
        print("OK · 单次真实计时超时保留链路，旧回执不破坏新回执分片")

        let near = request(link, 7)
        try await wait { second.sent.count == 4 }
        let warning = NSError(domain: CBErrorDomain, code: 18)
        let cached = try BLEWire.split(id: second.sent[3].id, op: 3, payload: Data([99]), mtu: 182)[0]
        deliver(link, second, down, cached, error: warning)
        try await ack(link, second, 7, near)
        let limited = request(link, 8)
        try await wait { second.sent.count == 5 }
        deliver(link, second, down, late, error: NSError(domain: CBErrorDomain, code: 17))
        try await expect(limited, .timeout)
        try await expect(request(link, 9), .timeout)
        precondition(second.sent.count == 5 && losses == 2)
        link.setForeground(true)
        let restored = request(link, 10)
        try await wait { second.sent.count == 6 }
        try await ack(link, second, 10, restored)
        print("OK · 模拟后台额度预警和耗尽，不误收旧值，返回前台后恢复")

        link.setForeground(false)
        lost(link, central, second, automatic: true)
        let abandoned = try await duringReconnect(link, 11)
        abandoned.cancel()
        let stop = Task { try await link.postStopIfConnected(Data([12])) }
        try await expect(stop, .disconnected)
        guard case .failure(is CancellationError) = await abandoned.result else {
            preconditionFailure("未取消等待中的请求")
        }
        link.centralManager(central, didConnect: second)
        link.peripheral(second, didUpdateNotificationStateFor: down, error: nil)
        precondition(central.delegate == nil && second.delegate == nil && losses == 3)
        precondition(central.cancellations.count == 1 && central.cancellations.first === second)
        precondition(central.scans == 1 && central.connections.count == 2 && second.sent.count == 6)
        precondition(CBCentralManager.instances.count == 1)
        print("OK · 重连时结束只取消一次，迟到回调不复活，不创建新连接或扫描")
        try await readback()
        try await fastReadback()
    }
}
#endif
