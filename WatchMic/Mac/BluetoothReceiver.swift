import Foundation
#if !PULL_RECEIVER_TEST
import CoreBluetooth
import os
#endif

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

    // Pull clients need no subscription, so there is no unsubscribe event.
    // Keep only the current assembly or last complete reply for each central.
    private struct PullSlot {
        var assembler = BLEWire.Assembly()
        var reply: Data?
        var expires = ContinuousClock.now + .seconds(2)
    }
    private var pullSlots: [UUID: PullSlot] = [:]
    private var pullCleanup: Task<Void, Never>?
    private var pull: CBMutableCharacteristic?
    #if !PULL_RECEIVER_TEST
    private let routeLog = OSLog(subsystem: "local.deskferry.mic.receiver", category: "Transport")
    #endif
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
        pullCleanup?.cancel()
        pullCleanup = nil
        pullSlots.removeAll()
        pull = nil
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
            let exchange = CBMutableCharacteristic(type: CBUUID(string: BLEWire.pullID),
                properties: [.read, .writeWithoutResponse, .write], value: nil,
                permissions: [.readable, .writeable])
            let channel = CBMutableService(type: CBUUID(string: BLEWire.serviceID), primary: true)
            channel.characteristics = [input, output, exchange]
            pull = exchange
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

    private func prunePullSlots() {
        let now = ContinuousClock.now
        pullSlots = pullSlots.filter { $0.value.expires > now }
    }

    // Arm at most one deadline. Renewals do not create one timer per frame.
    private func scheduleCleanup() {
        guard pullCleanup == nil, let next = pullSlots.values.map({ $0.expires }).min() else { return }
        pullCleanup = Task { [weak self] in
            do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.pullCleanup = nil
            self.prunePullSlots()
            self.scheduleCleanup()
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        guard peripheral === manager, request.characteristic.uuid == pull?.uuid else {
            return peripheral.respond(to: request, withResult: .readNotPermitted)
        }
        prunePullSlots()
        guard let reply = pullSlots[request.central.identifier]?.reply else {
            return peripheral.respond(to: request, withResult: .attributeNotFound)
        }
        guard (0...reply.count).contains(request.offset) else {
            return peripheral.respond(to: request, withResult: .invalidOffset)
        }
        // Long reads can include a final request exactly at the end of the value.
        request.value = Data(reply.dropFirst(request.offset))
        peripheral.respond(to: request, withResult: .success)
        #if !PULL_RECEIVER_TEST
        if request.offset == 0 && routeLog.isEnabled(type: .debug) {
            os_log("readback", log: routeLog, type: .debug)
        }
        #endif
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard peripheral === manager, let first = requests.first else { return }
        guard requests.count <= 64 else {
            return peripheral.respond(to: first, withResult: .insufficientResources)
        }
        let id = first.central.identifier
        let isPull = first.characteristic.uuid == pull?.uuid
        var draft: BLEWire.Assembly
        if isPull {
            prunePullSlots()
            guard pullSlots[id] != nil || pullSlots.count < 4 else {
                return peripheral.respond(to: first, withResult: .insufficientResources)
            }
            draft = pullSlots[id]?.assembler ?? BLEWire.Assembly()
        } else {
            guard let peer = peers[id] else {
                return peripheral.respond(to: first, withResult: .insufficientAuthorization)
            }
            draft = peer.lastWrite.duration(to: .now) > .seconds(2) ? BLEWire.Assembly() : peer.assembler
        }
        // Stage the complete ATT batch before dispatching any application events.
        var packets: [BLEWire.Packet] = []
        for request in requests {
            guard request.characteristic.uuid == (isPull ? pull : up)?.uuid, request.central.identifier == id else {
                return peripheral.respond(to: request, withResult: .writeNotPermitted)
            }
            // One reply slot means only one outstanding request in pull mode.
            if isPull && !packets.isEmpty {
                return peripheral.respond(to: request, withResult: .invalidPdu)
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
        if isPull {
            var slot = PullSlot(assembler: draft)
            if let packet = packets.first {
                let parts = response(to: packet, mtu: 512, single: true)
                guard peripheral === manager, pull != nil, parts.count == 1 else {
                    return peripheral.respond(to: first, withResult: .unlikelyError)
                }
                slot.reply = parts[0]
            }
            // Commit before acknowledging the final write. The central can
            // immediately read, and a partial next request hides the old value.
            pullSlots[id] = slot
            scheduleCleanup()
            return peripheral.respond(to: first, withResult: .success)
        }
        guard let peer = peers[id] else {
            return peripheral.respond(to: first, withResult: .insufficientAuthorization)
        }
        peer.assembler = draft
        peer.lastWrite = .now
        peripheral.respond(to: first, withResult: .success)
        for packet in packets {
            guard peripheral === manager, peers[peer.central.identifier] === peer else { return }
            reply(to: packet, peer: peer, peripheral: peripheral)
        }
    }

    private func response(to packet: BLEWire.Packet, mtu: Int, single: Bool) -> [Data] {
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
            let parts = try BLEWire.split(id: packet.id, op: packet.op, payload: result, mtu: mtu)
            guard !single || parts.count == 1 else { throw MicError.invalid }
            return parts
        } catch {
            return (try? BLEWire.split(id: packet.id, op: 255, payload: Data(), mtu: mtu)) ?? []
        }
    }

    private func reply(to packet: BLEWire.Packet, peer: Peer, peripheral: CBPeripheralManager) {
        let mtu = min(peer.central.maximumUpdateValueLength, 512)
        let fragments = response(to: packet, mtu: mtu, single: false)
        guard !fragments.isEmpty else { return }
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
