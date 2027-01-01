import Foundation
import CoreBluetooth

// Manager and all of its callbacks use the main queue. GATT subscription
// only selects a return path. MicSession still authenticates each message.
@MainActor
final class BluetoothReceiver: NSObject, @preconcurrency CBPeripheralManagerDelegate {
    var onRequest: ((String, Data) throws -> Data)?
    var onStatus: ((String) -> Void)?
    var onReady: (() -> Void)?
    var onSuspended: (() -> Void)?
    var onFailure: ((String) -> Void)?

    private final class Peer {
        let central: CBCentral
        var assembler = BLEWire.Assembly()
        var lastWrite = ContinuousClock.now
        var queue: [Data] = []
        var queuedAt = ContinuousClock.now
        init(_ central: CBCentral) { self.central = central }
    }

    private var manager: CBPeripheralManager?
    private var service: CBMutableService?
    private var up: CBMutableCharacteristic?
    private var down: CBMutableCharacteristic?
    private var peers: [UUID: Peer] = [:]
    private var blocked = false
    private let maxPending = 96

    func start() {
        guard manager == nil else { return }
        manager = CBPeripheralManager(delegate: self, queue: .main,
                                      options: [CBPeripheralManagerOptionShowPowerAlertKey: false])
    }

    func stop() {
        let old = manager
        manager = nil
        old?.delegate = nil
        if let old, old.state == .poweredOn {
            old.stopAdvertising()
            if let service { old.remove(service) }
        }
        reset()
    }

    private func reset() {
        service = nil
        up = nil
        down = nil
        blocked = false
        peers.removeAll()
    }

    private func fail(_ message: String) {
        stop()
        onFailure?(message)
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard peripheral === manager else { return }
        switch peripheral.state {
        case .poweredOn:
            guard service == nil else { return }
            let input = CBMutableCharacteristic(type: CBUUID(string: BLEWire.upID),
                properties: [.writeWithoutResponse, .write], value: nil, permissions: .writeable)
            let output = CBMutableCharacteristic(type: CBUUID(string: BLEWire.downID),
                properties: .notify, value: nil, permissions: [])
            let channel = CBMutableService(type: CBUUID(string: BLEWire.serviceID), primary: true)
            channel.characteristics = [input, output]
            up = input
            down = output
            service = channel
            peripheral.add(channel)
        case .unknown, .resetting:
            reset()
            onSuspended?()
            onStatus?("等待蓝牙就绪")
        case .poweredOff:
            // Hold the manager so the poweredOn callback can re-advertise.
            reset()
            onSuspended?()
            onStatus?("等待 Mac 打开蓝牙")
        case .unauthorized: fail("请允许屏渡麦克风使用蓝牙")
        case .unsupported: fail("这台 Mac 不支持蓝牙外设模式")
        @unknown default: fail("蓝牙暂时不可用")
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard peripheral === manager, service.uuid == self.service?.uuid else { return }
        guard error == nil else { return fail("无法发布蓝牙麦克风服务") }
        peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [service.uuid]])
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        guard peripheral === manager, service != nil else { return }
        guard error == nil else { return fail("无法开启蓝牙广播") }
        onStatus?("蓝牙已就绪，等待手表")
        onReady?()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didSubscribeTo characteristic: CBCharacteristic) {
        guard peripheral === manager, characteristic.uuid == down?.uuid,
              peers.count < 4 || peers[central.identifier] != nil else { return }
        peers[central.identifier] = Peer(central)
        onStatus?("蓝牙已连接")
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard peripheral === manager, characteristic.uuid == down?.uuid else { return }
        peers.removeValue(forKey: central.identifier)
        if peers.isEmpty {
            blocked = false
            onStatus?("蓝牙已就绪，等待手表")
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard peripheral === manager, let first = requests.first else { return }
        guard let peer = peers[first.central.identifier] else {
            return peripheral.respond(to: first, withResult: .insufficientAuthorization)
        }
        guard requests.count <= 64 else {
            return peripheral.respond(to: first, withResult: .insufficientResources)
        }
        // Stage the complete ATT batch before dispatching any application events.
        var draft = peer.lastWrite.duration(to: .now) > .seconds(2) ? BLEWire.Assembly() : peer.assembler
        var packets: [BLEWire.Packet] = []
        for request in requests {
            guard request.characteristic.uuid == up?.uuid, request.central.identifier == peer.central.identifier else {
                return peripheral.respond(to: request, withResult: .writeNotPermitted)
            }
            guard request.offset == 0 else {
                return peripheral.respond(to: request, withResult: .invalidOffset)
            }
            guard let bytes = request.value, (1...512).contains(bytes.count) else {
                return peripheral.respond(to: request, withResult: .invalidAttributeValueLength)
            }
            do {
                if let message = try draft.feed(bytes) { packets.append(message) }
            } catch {
                return peripheral.respond(to: request, withResult: .invalidPdu)
            }
        }
        peer.assembler = draft
        peer.lastWrite = .now
        peripheral.respond(to: first, withResult: .success)
        for packet in packets {
            guard peripheral === manager, peers[peer.central.identifier] === peer else { return }
            reply(to: packet, peer: peer, peripheral: peripheral)
        }
    }

    private func reply(to packet: BLEWire.Packet, peer: Peer, peripheral: CBPeripheralManager) {
        let mtu = min(peer.central.maximumUpdateValueLength, 512)
        let fragments: [Data]
        do {
            guard let handle = onRequest else { throw MicError.invalid }
            let path: String
            switch packet.op {
            case 1: path = "/v1/begin"
            case 2: path = "/v1/reveal"
            case 3: path = "/v1/stream"
            default: throw MicError.invalid
            }
            let result = try handle(path, packet.payload)
            fragments = try BLEWire.split(id: packet.id, op: packet.op, payload: result, mtu: mtu)
        } catch {
            guard let rejection = try? BLEWire.split(id: packet.id, op: 255, payload: Data(), mtu: mtu) else { return }
            fragments = rejection
        }
        guard peripheral === manager, peers[peer.central.identifier] === peer else { return }
        if peer.queuedAt.duration(to: .now) > .seconds(2) { peer.queue.removeAll() }
        // Never truncate a response or grow an unbounded queue on a stalled link.
        guard fragments.count <= maxPending - peer.queue.count else { return }
        if peer.queue.isEmpty { peer.queuedAt = .now }
        peer.queue.append(contentsOf: fragments)
        drain(peripheral)
    }

    private func drain(_ peripheral: CBPeripheralManager) {
        guard !blocked, let down else { return }
        for peer in peers.values {
            if peer.queuedAt.duration(to: .now) > .seconds(2) { peer.queue.removeAll() }
            while let data = peer.queue.first {
                guard peripheral.updateValue(data, for: down, onSubscribedCentrals: [peer.central]) else {
                    blocked = true
                    return
                }
                peer.queue.removeFirst()
            }
        }
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        guard peripheral === manager else { return }
        blocked = false
        drain(peripheral)
    }
}
