#if PULL_RECEIVER_TEST
import Foundation

// CoreBluetooth stand-ins. Only the real receiver and BLEWire framing run.
let CBPeripheralManagerOptionShowPowerAlertKey = "alert"
let CBAdvertisementDataServiceUUIDsKey = "services"
struct CBUUID: Equatable { let string: String }
enum CBManagerState { case poweredOn, poweredOff, resetting, unknown, unsupported, unauthorized }
struct Flags: OptionSet {
    let rawValue: Int
    static let read = Flags(rawValue: 1)
    static let write = Flags(rawValue: 2)
    static let writeWithoutResponse = Flags(rawValue: 4)
    static let notify = Flags(rawValue: 8)
    static let readable = Flags(rawValue: 16)
    static let writeable = Flags(rawValue: 32)
}
enum ATT {
    case success, insufficientAuthorization, insufficientResources, invalidPdu, invalidOffset
    case writeNotPermitted, readNotPermitted, attributeNotFound, invalidAttributeValueLength, unlikelyError
}
final class CBCentral {
    let identifier = UUID()
    let maximumUpdateValueLength = 20
}
final class CBMutableCharacteristic {
    let uuid: CBUUID
    let properties: Flags
    let permissions: Flags
    init(type: CBUUID, properties: Flags, value: Data?, permissions: Flags) {
        precondition(value == nil)
        self.uuid = type
        self.properties = properties
        self.permissions = permissions
    }
}
typealias CBCharacteristic = CBMutableCharacteristic
final class CBMutableService {
    let uuid: CBUUID
    var characteristics: [CBCharacteristic]?
    init(type: CBUUID, primary: Bool) { uuid = type }
}
typealias CBService = CBMutableService
final class CBATTRequest {
    let central: CBCentral
    let characteristic: CBCharacteristic
    let offset: Int
    var value: Data?
    init(_ central: CBCentral, _ characteristic: CBCharacteristic, _ value: Data? = nil, offset: Int = 0) {
        self.central = central
        self.characteristic = characteristic
        self.value = value
        self.offset = offset
    }
}
protocol CBPeripheralManagerDelegate: AnyObject {
    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager)
}
final class CBPeripheralManager {
    weak var delegate: CBPeripheralManagerDelegate?
    static var last: CBPeripheralManager!
    var state = CBManagerState.poweredOn
    var service: CBService!
    var replies: [ATT] = []
    var notifications: [(Data, CBCharacteristic, CBCentral)] = []
    var onResponse: (() -> Void)?
    init(delegate: CBPeripheralManagerDelegate?, queue: DispatchQueue?, options: [String: Any]) {
        self.delegate = delegate
        Self.last = self
    }
    func startAdvertising(_ data: [String: Any]) {}
    func stopAdvertising() {}
    func add(_ service: CBMutableService) { self.service = service }
    func remove(_ service: CBMutableService) { self.service = nil }
    func respond(to request: CBATTRequest, withResult result: ATT) {
        replies.append(result)
        let callback = onResponse
        onResponse = nil
        callback?()
    }
    func updateValue(_ value: Data, for target: CBMutableCharacteristic,
                     onSubscribedCentrals centrals: [CBCentral]?) -> Bool {
        guard let central = centrals?.first else { preconditionFailure("必须指定通知接收方") }
        precondition(centrals?.count == 1 && value.count <= central.maximumUpdateValueLength)
        notifications.append((value, target, central))
        return true
    }
}

@main @MainActor
struct PullReceiverTests {
    static func main() async throws {
        let receiver = BluetoothReceiver()
        let a = CBCentral(), b = CBCentral(), c = CBCentral(), d = CBCentral(), e = CBCentral()
        var paths: [String] = []
        receiver.onRequest = { path, data in
            paths.append(path)
            if data.first == 255 { throw MicError.invalid }
            return data
        }
        receiver.start()
        let manager = CBPeripheralManager.last!
        receiver.peripheralManagerDidUpdateState(manager)
        func find(_ uuid: String) -> CBCharacteristic {
            manager.service.characteristics!.first { $0.uuid == CBUUID(string: uuid) }!
        }
        let pull = find(BLEWire.pullID), up = find(BLEWire.upID), down = find(BLEWire.downID)
        precondition(pull.properties == [.read, .write, .writeWithoutResponse])
        precondition(pull.permissions == [.readable, .writeable])

        func read(_ central: CBCentral, offset: Int = 0, expecting: ATT = .success,
                  characteristic: CBCharacteristic? = nil) -> Data? {
            let request = CBATTRequest(central, characteristic ?? pull, offset: offset)
            let count = manager.replies.count
            receiver.peripheralManager(manager, didReceiveRead: request)
            precondition(manager.replies.count == count + 1 && manager.replies.last == expecting)
            if expecting != .success { precondition(request.value == nil) }
            return request.value
        }
        func write(_ requests: [CBATTRequest], expecting: ATT = .success) {
            let count = manager.replies.count
            receiver.peripheralManager(manager, didReceiveWrite: requests)
            precondition(manager.replies.count == count + 1 && manager.replies.last == expecting)
        }
        func frames(_ id: UInt16, op: UInt8 = 3, size: Int = 1, byte: UInt8 = 42, mtu: Int = 512) throws -> [Data] {
            try BLEWire.split(id: id, op: op, payload: Data(repeating: byte, count: size), mtu: mtu)
        }

        let long = try frames(1, size: 505, mtu: 182)
        let expected = try frames(1, size: 505)[0]
        write([CBATTRequest(a, pull, long[0])])
        _ = read(a, expecting: .attributeNotFound)
        let pair = try frames(2, op: 1)[0]
        write([CBATTRequest(b, pull, pair)])
        precondition(read(b) == pair)
        // Deliberately read *inside* the final write response.
        let count = manager.replies.count
        manager.onResponse = {
            precondition(manager.replies.last == .success && read(a) == expected)
        }
        receiver.peripheralManager(manager, didReceiveWrite: long.dropFirst().map { CBATTRequest(a, pull, $0) })
        precondition(manager.replies.count == count + 2 && paths == ["/v1/begin", "/v1/stream"])
        precondition(read(a, offset: 180) == Data(expected.dropFirst(180)))
        precondition(read(a, offset: 512) == Data())
        _ = read(a, offset: 513, expecting: .invalidOffset)
        _ = read(c, expecting: .attributeNotFound)
        _ = read(a, expecting: .readNotPermitted, characteristic: down)
        precondition(read(b) == pair && manager.notifications.isEmpty)
        print("OK · 无订阅交错分片、先存后答、独立回执、512 字节长读与边界")

        write([CBATTRequest(a, pull, long[0])])
        _ = read(a, expecting: .attributeNotFound)
        write([CBATTRequest(a, pull, long[1]), CBATTRequest(b, pull, long[2])], expecting: .writeNotPermitted)
        write([CBATTRequest(a, pull, long[1]), CBATTRequest(a, up, long[2])], expecting: .writeNotPermitted)
        write([CBATTRequest(a, pull, long[1], offset: 1)], expecting: .invalidOffset)
        write([CBATTRequest(a, pull, Data([0]))], expecting: .invalidPdu)
        write([CBATTRequest(a, pull, pair), CBATTRequest(a, pull, pair)], expecting: .invalidPdu)
        precondition(paths.count == 2)
        write(long.dropFirst().map { CBATTRequest(a, pull, $0) })
        precondition(read(a) == expected && paths.count == 3)
        for (id, fragments) in [(UInt16(3), try frames(3, byte: 255)), (4, try frames(4, size: 506))] {
            write(fragments.map { CBATTRequest(a, pull, $0) })
            let rejection = try BLEWire.split(id: id, op: 255, payload: Data(), mtu: 512)[0]
            precondition(read(a) == rejection)
        }
        precondition(manager.notifications.isEmpty)
        print("OK · 新请求隐藏旧应答、批次原子校验、无效或超长应答返回 255")

        write([CBATTRequest(b, up, pair)], expecting: .insufficientAuthorization)
        receiver.peripheralManager(manager, central: b, didSubscribeTo: down)
        let reveal = try frames(5, op: 2, size: 32)[0]
        write([CBATTRequest(b, up, reveal)])
        precondition(paths.last == "/v1/reveal" && manager.notifications.count == 3)
        var assembler = BLEWire.Assembly()
        var result: BLEWire.Packet?
        for (fragment, target, central) in manager.notifications {
            precondition(target === down && central === b)
            result = try assembler.feed(fragment)
        }
        precondition(result?.id == 5 && result?.op == 2 && result?.payload.count == 32)
        receiver.peripheralManager(manager, central: b, didUnsubscribeFrom: down)
        precondition(read(b) == pair)
        print("OK · 旧版仍需订阅并分片通知，同一设备的新旧通道独立")

        write([CBATTRequest(c, pull, long[0])])
        write([CBATTRequest(d, pull, pair)])
        write([CBATTRequest(e, pull, pair)], expecting: .insufficientResources)
        try await Task.sleep(for: .milliseconds(2100))
        _ = read(d, expecting: .attributeNotFound)
        write([CBATTRequest(c, pull, long[1])], expecting: .invalidPdu)
        write([CBATTRequest(e, pull, pair)])
        precondition(read(e) == pair)
        manager.state = .resetting
        receiver.peripheralManagerDidUpdateState(manager)
        manager.state = .poweredOn
        receiver.peripheralManagerDidUpdateState(manager)
        _ = read(e, expecting: .attributeNotFound)
        receiver.stop()
        print("OK · 限 4 个中央设备、过期释放并丢弃半包、蓝牙重置清空")
    }
}
#endif
