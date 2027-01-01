import Foundation
#if !RADIO_TEST
import CoreBluetooth
#endif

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
        let fast: Bool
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
    private var deferredRead: Task<Void, Never>?
    private var rereads = 0
    private var needsBarrier = false
    private var directRead: Bool { usesReadback && pending?.fast == true && !needsBarrier }
    private var fragments: ArraySlice<Data> = []
    private var assembler = BLEWire.Assembly()
    // The readback characteristic is deliberately never subscribed to.
    // A successful ATT write is NOT an authenticated application reply.
    private var usesReadback: Bool { tx != nil && tx === rx }
    private var readyForTraffic: Bool {
        !waitingForSystem && peer?.state == .connected && tx != nil &&
            (usesReadback || rx?.isNotifying == true)
    }
    // Core Bluetooth callbacks only identify a characteristic. Keep the
    // issue order even when Stop cancels a request before its ATT callback.
    private var writesDue: [UUID] = []
    private var readsDue: [UUID] = []

    private var foreground = false
    // A lookup hint for this launch only. Pairing and authenticated RPCs
    // remain mandatory even after Core Bluetooth restores the transport.
    private var known: UUID?
    private var replyMisses = 0
    private var joinMisses = 0
    private var waitingForSystem = false
    private var backgroundBudgetExceeded = false
    private var sent: UUID?

    func authenticated() {
        guard readyForTraffic, let peer else { return }
        known = peer.identifier
        replyMisses = 0
        joinMisses = 0
    }

    func forget() {
        stop()
        known = nil
    }

    func setForeground(_ active: Bool) {
        foreground = active
        if active { backgroundBudgetExceeded = false }
        guard let central, central.state == .poweredOn else { return }
        if !active && central.isScanning { central.stopScan() }
        if active && pending != nil && peer == nil { beginLink(central) }
    }

    func postStopIfConnected(_ body: Data) async throws -> Data {
        try Task.checkCancellation()
        guard readyForTraffic else { stop(); throw Failure.disconnected }
        return try await post("stream", body, stopping: true)
    }

    private func deadline(_ token: UUID, milliseconds: Int) {
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(milliseconds)) } catch { return }
            guard let self, !Task.isCancelled, self.pending?.token == token else { return }
            self.expired()
        }
    }

    private func expired() {
        // A missed notification does not imply that the BLE link was lost.
        // In particular, watchOS can delay the disconnect delegate callback.
        if sent != nil {
            if directRead {
                needsBarrier = true
                MicTrace.note("读取未就绪，恢复末片确认")
            }
            replyMisses += 1
            MicTrace.note("回执超时 " + String(replyMisses))
            if replyMisses < 3 || peer?.state != .connected {
                finish(.failure(Failure.timeout))
                return
            }
            MicTrace.note("连续无回执，重建蓝牙")
        } else if waitingForSystem {
            // Give the OS a chance to finish reconnecting. Use a fresh
            // audio request, never replay the frame that expired here.
            joinMisses += 1
            if joinMisses < 2 {
                finish(.failure(Failure.timeout))
                return
            }
            MicTrace.note("系统重连未完成，改为直连")
            joinMisses = 0
        } else {
            joinMisses += 1
            MicTrace.note(peer == nil ? "未发现接收器" : "连接或订阅超时")
        }
        disconnect(peer == nil ? Failure.missing : Failure.timeout)
    }

    private func attach(_ peripheral: CBPeripheral, to central: CBCentralManager) {
        peer = peripheral
        peripheral.delegate = self
        waitingForSystem = false
        central.connect(peripheral, options: [CBConnectPeripheralOptionEnableAutoReconnect: true])
        onStatus?("正在连接 Mac 蓝牙")
    }

    private func beginLink(_ central: CBCentralManager) {
        guard pending != nil, !central.isScanning, peer == nil else { return }
        if let known, (!foreground || joinMisses < 2),
           let device = central.retrievePeripherals(withIdentifiers: [known]).first {
            MicTrace.note("直连上次的 Mac")
            attach(device, to: central)
            return
        }
        // Don't spend the background discovery budget looking for a new
        // device. A foreground retry can discover a Mac whose ID changed.
        guard foreground else {
            onStatus?("抬腕打开应用以重新查找 Mac")
            finish(.failure(Failure.missing))
            return
        }
        joinMisses = 0
        central.scanForPeripherals(withServices: [CBUUID(string: BLEWire.serviceID)])
        onStatus?("正在查找附近的 Mac")
    }

    func post(_ path: String, _ body: Data, stopping: Bool = false, fast: Bool = false) async throws -> Data {
        let op: UInt8
        switch path {
        case "begin": op = 1
        case "reveal": op = 2
        case "stream": op = 3
        default: throw MicError.invalid
        }
        try Task.checkCancellation()
        if path == "begin" { known = nil }
        if backgroundBudgetExceeded && !foreground && !stopping {
            onStatus?("请抬腕打开应用以恢复连接")
            throw Failure.timeout
        }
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
                pending = Request(token: token, id: nextID, op: op, data: body,
                                  fast: fast && op == 3 && !stopping, continuation: continuation)
                if readyForTraffic {
                    sendRequest()
                } else if stopping {
                    stop()
                } else {
                    deadline(token, milliseconds: op == 1 ? 18_000 : (known == nil ? 9000 : 3500))
                    if let central {
                        centralManagerDidUpdateState(central)
                    } else {
                        central = CBCentralManager(delegate: self, queue: .main)
                    }
                }
            }
        } onCancel: { [weak self] in
            Task { @MainActor in
                guard let self, self.pending?.token == token else { return }
                if self.readyForTraffic {
                    self.finish(.failure(CancellationError()))
                } else {
                    self.stop()
                }
            }
        }
    }

    func stop() {
        joinMisses = 0
        disconnect(CancellationError())
    }

    private func finish(_ result: Result<Data, Error>) {
        timeout?.cancel()
        timeout = nil
        deferredRead?.cancel()
        deferredRead = nil
        rereads = 0
        sent = nil
        assembler = BLEWire.Assembly()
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
            if let peer, waitingForSystem || peer.state != .disconnected { central.cancelPeripheralConnection(peer) }
        }
        waitingForSystem = false
        replyMisses = 0
        central = nil
        peer = nil
        tx = nil
        rx = nil
        writesDue.removeAll()
        readsDue.removeAll()
        assembler = BLEWire.Assembly()
        finish(.failure(error))
        if !(error is CancellationError) { onDisconnect?() }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === self.central else { return }
        switch central.state {
        case .unknown: break
        case .poweredOn: beginLink(central)
        case .poweredOff: disconnect(Failure.disabled)
        case .unauthorized: disconnect(Failure.denied)
        case .unsupported: disconnect(Failure.unsupported)
        case .resetting: disconnect(Failure.disconnected)
        @unknown default: disconnect(Failure.unsupported)
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === self.central, foreground, central.isScanning, pending != nil, peer == nil else { return }
        central.stopScan()
        attach(peripheral, to: central)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard central === self.central, peripheral === peer else { return }
        waitingForSystem = false
        tx = nil
        rx = nil
        writesDue.removeAll()
        readsDue.removeAll()
        needsBarrier = false
        MicTrace.note("蓝牙连接成功")
        peripheral.discoverServices([CBUUID(string: BLEWire.serviceID)])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        guard central === self.central, peripheral === peer else { return }
        joinMisses += 1
        MicTrace.note("直连失败" + code(error))
        disconnect(Failure.disconnected)
    }

    private func code(_ error: Error?) -> String {
        guard let e = error as NSError? else { return "" }
        let label = e.domain == CBErrorDomain ? " CB " : " 错误 "
        return label + String(e.code)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        lost(central, peripheral, reconnecting: false, error: error)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        timestamp: CFAbsoluteTime, isReconnecting: Bool, error: Error?) {
        lost(central, peripheral, reconnecting: isReconnecting, error: error)
    }

    private func lost(_ central: CBCentralManager, _ device: CBPeripheral,
                      reconnecting: Bool, error: Error?) {
        guard central === self.central, device === peer else { return }
        MicTrace.note((reconnecting ? "蓝牙断开，系统重连" : "蓝牙断开") + code(error))
        tx = nil
        rx = nil
        writesDue.removeAll()
        readsDue.removeAll()
        replyMisses = 0
        waitingForSystem = reconnecting
        if !reconnecting {
            device.delegate = nil
            peer = nil
        }
        // Do not tear down central, or call cancelPeripheralConnection while
        // Core Bluetooth is trying to restore this peer in the background.
        finish(.failure(Failure.disconnected))
        onDisconnect?()
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard peripheral === peer, !waitingForSystem, peripheral.state == .connected,
              invalidatedServices.contains(where: { $0.uuid == CBUUID(string: BLEWire.serviceID) }) else { return }
        disconnect(Failure.disconnected)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === peer, !waitingForSystem, peripheral.state == .connected else { return }
        guard error == nil, let service = peripheral.services?.first(where: {
            $0.uuid == CBUUID(string: BLEWire.serviceID)
        }) else { disconnect(Failure.service); return }
        peripheral.discoverCharacteristics([CBUUID(string: BLEWire.pullID),
                                             CBUUID(string: BLEWire.upID), CBUUID(string: BLEWire.downID)],
                                             for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        guard peripheral === peer, !waitingForSystem, peripheral.state == .connected,
              service.uuid == CBUUID(string: BLEWire.serviceID),
              peripheral.services?.contains(where: { $0 === service }) == true else { return }
        guard error == nil, let list = service.characteristics else {
            joinMisses += 1
            disconnect(Failure.service)
            return
        }
        if let channel = list.first(where: { $0.uuid == CBUUID(string: BLEWire.pullID) }),
           channel.properties.contains(.read), channel.properties.contains(.write),
           channel.properties.contains(.writeWithoutResponse) {
            tx = channel
            rx = channel
            MicTrace.note("手表主动读取回执")
            sendRequest()
            return
        }
        guard let up = list.first(where: { $0.uuid == CBUUID(string: BLEWire.upID) }),
              let down = list.first(where: { $0.uuid == CBUUID(string: BLEWire.downID) }),
              up.properties.contains(.writeWithoutResponse), down.properties.contains(.notify)
        else { disconnect(Failure.service); return }
        tx = up
        rx = down
        peripheral.setNotifyValue(true, for: down)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard peripheral === peer, characteristic === rx, !usesReadback else { return }
        guard error == nil, readyForTraffic else {
            MicTrace.note("订阅失败" + code(error))
            disconnect(Failure.service)
            return
        }
        MicTrace.note("回执已订阅")
        sendRequest()
    }

    private func sendRequest() {
        guard let peer, let pending, sent != pending.token else { return }
        sent = pending.token
        deadline(pending.token, milliseconds: pending.op == 3 ? 950 : 2_000)
        do {
            let commandMTU = peer.maximumWriteValueLength(for: .withoutResponse)
            let mtu = usesReadback && !directRead ? min(commandMTU, peer.maximumWriteValueLength(for: .withResponse)) : commandMTU
            fragments = try BLEWire.split(id: pending.id, op: pending.op, payload: pending.data, mtu: mtu)[...]
            pump(peer)
        } catch {
            finish(.failure(error))
        }
    }

    private func pump(_ peripheral: CBPeripheral) {
        guard peripheral === peer, let tx, let pending, readyForTraffic else { return }
        // Send a bounded burst. On CoreBluetooth backpressure resume only
        // from peripheralIsReady, leaving the UI responsive for an early stop.
        for _ in 0..<12 {
            // Control requests always wait for the final write response.
            // Audio and identical probes can read immediately after queuing
            // the last fragment. Only a matching authenticated reply counts.
            if usesReadback, fragments.count == 1 {
                if directRead && !peripheral.canSendWriteWithoutResponse { return }
                guard let last = fragments.popFirst() else { return }
                guard writesDue.count + readsDue.count < 4 else {
                    disconnect(Failure.timeout)
                    return
                }
                if directRead {
                    peripheral.writeValue(last, for: tx, type: .withoutResponse)
                    readsDue.append(pending.token)
                    peripheral.readValue(for: tx)
                } else {
                    writesDue.append(pending.token)
                    peripheral.writeValue(last, for: tx, type: .withResponse)
                }
                return
            }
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

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard peripheral === peer, characteristic === tx, usesReadback, readyForTraffic,
              !writesDue.isEmpty else { return }
        let token = writesDue.removeFirst()
        guard let pending, sent == pending.token, token == pending.token, fragments.isEmpty else { return }
        if let error {
            MicTrace.note("蓝牙写入失败" + code(error))
            expired()
            return
        }
        readsDue.append(pending.token)
        peripheral.readValue(for: characteristic)
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        pump(peripheral)
    }

    // The read can arrive before a write command. Give the receiver a
    // bounded opportunity to finish. Never repeat a write or extend the
    // original deadline, even if the remote endpoint only returns old IDs.
    private func rereadIfEarly() {
        guard directRead, let token = pending?.token, sent == token else { return }
        guard rereads < 2 else { expired(); return }
        rereads += 1
        deferredRead = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(12)) } catch { return }
            guard let self, !Task.isCancelled, self.pending?.token == token,
                  self.directRead, self.readyForTraffic, let peer = self.peer,
                  let rx = self.rx else { return }
            self.readsDue.append(token)
            peer.readValue(for: rx)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard peripheral === peer, characteristic === rx else { return }
        if usesReadback {
            guard readyForTraffic, !readsDue.isEmpty else { return }
            let token = readsDue.removeFirst()
            guard let pending, token == pending.token else { return }
        }
        if let issue = error as NSError? {
            if directRead, issue.domain == CBATTErrorDomain,
               issue.code == CBATTError.Code.attributeNotFound.rawValue {
                rereadIfEarly()
                return
            }
            // Watch background-budget notifications have their own error
            // codes. Their characteristic.value may be a previous response.
            if issue.domain == CBErrorDomain {
                if issue.code == CBError.Code.leGattNearBackgroundNotificationLimit.rawValue {
                    MicTrace.note("后台蓝牙额度预警 CB 18")
                    return
                }
                if issue.code == CBError.Code.leGattExceededBackgroundNotificationLimit.rawValue {
                    MicTrace.note("后台蓝牙额度已用完 CB 17")
                    backgroundBudgetExceeded = !foreground
                    finish(.failure(Failure.timeout))
                    onStatus?("请抬腕打开应用以恢复连接")
                    return
                }
            }
            // Only the actual disconnect callback can tell us whether the
            // system is reconnecting. Leave the manager alive until then.
            MicTrace.note((usesReadback ? "蓝牙读取失败" : "蓝牙通知出错") + code(error))
            if pending != nil { expired() }
            return
        }
        guard let pending, sent == pending.token, let data = characteristic.value, data.count >= 3 else { return }
        // Ignore a late fragment before it can reset the current assembly.
        let first = data.startIndex
        let id = UInt16(data[first + 1]) << 8 | UInt16(data[first + 2])
        guard id == pending.id else { rereadIfEarly(); return }
        do {
            guard let reply = try assembler.feed(data), reply.id == pending.id else { return }
            if reply.op == 255, reply.payload.isEmpty {
                finish(.failure(MicError.busy))
            } else if reply.op == pending.op, fragments.isEmpty {
                finish(.success(reply.payload))
            } else {
                finish(.failure(MicError.invalid))
            }
        } catch {
            finish(.failure(error))
        }
    }
}
