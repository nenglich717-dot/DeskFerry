import Foundation
import CoreBluetooth

// CoreBluetooth callbacks run on the main queue specified below. Nothing
// instantiates a central (or requests Bluetooth access) until the first post.
@MainActor
final class BluetoothLink: NSObject, @preconcurrency CBCentralManagerDelegate,
                           @preconcurrency CBPeripheralDelegate {
    enum Failure: String, LocalizedError {
        case disabled = "请打开手表蓝牙"
        case denied = "请允许屏渡麦克风使用蓝牙"
        case unsupported = "手表暂不支持蓝牙连接"
        case missing = "未找到 Mac，请在附近开启蓝牙接收"
        case disconnected = "与 Mac 的蓝牙连接中断"
        case service = "请检查两端的蓝牙接收版本"
        case timeout = "等待 Mac 蓝牙回应超时"
        var errorDescription: String? { rawValue }
    }

    private struct Request {
        let token: UUID
        let id: UInt16
        let op: UInt8
        let data: Data
        let continuation: CheckedContinuation<Data, Error>
    }

    var onStatus: ((String) -> Void)?
    var onDisconnect: (() -> Void)?
    private var central: CBCentralManager?
    private var peer: CBPeripheral?
    private var tx: CBCharacteristic?
    private var rx: CBCharacteristic?
    private var nextID = UInt16.random(in: 1...UInt16.max)
    private var pending: Request?
    private var timeout: Task<Void, Never>?
    private var fragments: ArraySlice<Data> = []
    private var assembler = BLEWire.Assembly()
    private var subscribed: Bool { peer?.state == .connected && rx?.isNotifying == true && tx != nil }

    func post(_ path: String, _ body: Data) async throws -> Data {
        let op: UInt8
        switch path {
        case "begin": op = 1
        case "reveal": op = 2
        case "stream": op = 3
        default: throw MicError.invalid
        }
        try Task.checkCancellation()
        let token = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                // WatchLink has one sequential sender. A stop RPC may arrive
                // before cancellation of a suspended audio RPC reaches this actor.
                if pending != nil { finish(.failure(CancellationError())) }
                nextID = nextID == .max ? 1 : nextID + 1
                pending = Request(token: token, id: nextID, op: op, data: body, continuation: continuation)
                let limit = subscribed ? 2 : (op == 1 ? 18 : 9)
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(limit)) } catch { return }
                    guard let self, self.pending?.token == token else { return }
                    self.disconnect(self.peer == nil ? Failure.missing : Failure.timeout)
                }
                if subscribed {
                    sendRequest()
                } else if let central {
                    centralManagerDidUpdateState(central)
                } else {
                    central = CBCentralManager(delegate: self, queue: .main)
                }
            }
        } onCancel: { [weak self] in
            Task { @MainActor in
                guard let self, self.pending?.token == token else { return }
                if self.subscribed {
                    self.finish(.failure(CancellationError()))
                } else {
                    self.stop()
                }
            }
        }
    }

    func stop() { disconnect(CancellationError()) }

    private func finish(_ result: Result<Data, Error>) {
        timeout?.cancel()
        timeout = nil
        fragments = []
        let request = pending
        pending = nil
        request?.continuation.resume(with: result)
    }

    private func disconnect(_ error: Error) {
        central?.delegate = nil
        peer?.delegate = nil
        if let central, central.state == .poweredOn {
            if central.isScanning { central.stopScan() }
            if let peer, peer.state != .disconnected { central.cancelPeripheralConnection(peer) }
        }
        central = nil
        peer = nil
        tx = nil
        rx = nil
        assembler = BLEWire.Assembly()
        finish(.failure(error))
        if !(error is CancellationError) { onDisconnect?() }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === self.central else { return }
        switch central.state {
        case .unknown: break
        case .poweredOn:
            guard pending != nil, !central.isScanning, peer == nil else { return }
            central.scanForPeripherals(withServices: [CBUUID(string: BLEWire.serviceID)])
            onStatus?("正在查找附近的 Mac")
        case .poweredOff: disconnect(Failure.disabled)
        case .unauthorized: disconnect(Failure.denied)
        case .unsupported: disconnect(Failure.unsupported)
        case .resetting: disconnect(Failure.disconnected)
        @unknown default: disconnect(Failure.unsupported)
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === self.central, pending != nil, peer == nil else { return }
        central.stopScan()
        peer = peripheral
        peripheral.delegate = self
        central.connect(peripheral)
        onStatus?("正在连接 Mac 蓝牙")
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard central === self.central, peripheral === peer else { return }
        peripheral.discoverServices([CBUUID(string: BLEWire.serviceID)])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        guard central === self.central, peripheral === peer else { return }
        disconnect(Failure.disconnected)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        guard central === self.central, peripheral === peer else { return }
        disconnect(Failure.disconnected)
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard peripheral === peer,
              invalidatedServices.contains(where: { $0.uuid == CBUUID(string: BLEWire.serviceID) }) else { return }
        disconnect(Failure.disconnected)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === peer else { return }
        guard error == nil, let service = peripheral.services?.first(where: {
            $0.uuid == CBUUID(string: BLEWire.serviceID)
        }) else { disconnect(Failure.service); return }
        peripheral.discoverCharacteristics([CBUUID(string: BLEWire.upID), CBUUID(string: BLEWire.downID)],
                                             for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        guard peripheral === peer, service.uuid == CBUUID(string: BLEWire.serviceID) else { return }
        guard error == nil, let list = service.characteristics,
              let up = list.first(where: { $0.uuid == CBUUID(string: BLEWire.upID) }),
              let down = list.first(where: { $0.uuid == CBUUID(string: BLEWire.downID) }),
              up.properties.contains(.writeWithoutResponse), down.properties.contains(.notify)
        else { disconnect(Failure.service); return }
        tx = up
        rx = down
        peripheral.setNotifyValue(true, for: down)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard peripheral === peer, characteristic === rx else { return }
        guard error == nil, subscribed else { disconnect(Failure.service); return }
        sendRequest()
    }

    private func sendRequest() {
        guard let peer, let pending else { return }
        do {
            let mtu = peer.maximumWriteValueLength(for: .withoutResponse)
            fragments = try BLEWire.split(id: pending.id, op: pending.op, payload: pending.data, mtu: mtu)[...]
            pump(peer)
        } catch {
            finish(.failure(error))
        }
    }

    private func pump(_ peripheral: CBPeripheral) {
        guard peripheral === peer, let tx, let pending, subscribed else { return }
        // Send a bounded burst. On CoreBluetooth backpressure resume only
        // from peripheralIsReady, leaving the UI responsive for an early stop.
        for _ in 0..<12 {
            guard peripheral.canSendWriteWithoutResponse, let next = fragments.popFirst() else { return }
            peripheral.writeValue(next, for: tx, type: .withoutResponse)
        }
        guard !fragments.isEmpty, peripheral.canSendWriteWithoutResponse else { return }
        let token = pending.token
        Task { [weak self, weak peripheral] in
            guard let self, let peripheral, self.pending?.token == token else { return }
            self.pump(peripheral)
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        pump(peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard peripheral === peer, characteristic === rx else { return }
        guard error == nil, let data = characteristic.value else { disconnect(Failure.disconnected); return }
        do {
            // Finish assembling a late reply even if the caller has cancelled
            // its request. Only the current id can ever resume its continuation.
            guard let reply = try assembler.feed(data),
                  let pending, reply.id == pending.id else { return }
            if reply.op == 255, reply.payload.isEmpty {
                finish(.failure(MicError.busy))
            } else if reply.op == pending.op, fragments.isEmpty {
                finish(.success(reply.payload))
            } else {
                disconnect(MicError.invalid)
            }
        } catch {
            disconnect(error)
        }
    }
}
