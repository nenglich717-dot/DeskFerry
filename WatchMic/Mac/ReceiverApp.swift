import SwiftUI
import AppKit
import Combine
import os

@MainActor final class DeskMic: ObservableObject {
    @Published private(set) var ready = false
    @Published private(set) var device = false
    @Published private(set) var waiting = false
    @Published private(set) var live = false
    @Published private(set) var delivering = false
    @Published private(set) var code: String?
    @Published private(set) var paired = false
    @Published private(set) var pairing = false
    @Published private(set) var level: Double = 0
    @Published private(set) var problem: String?
    @Published private(set) var radioStatus = ""
    @Published private(set) var nearby = false
    private var lastStandby: TimeInterval?
    @Published private(set) var checkCount = 0
    var bluetoothDetail: String {
        if live { return delivering ? "正在向虚拟麦克风送音" : "已收音，等待应用使用麦克风" }
        if paired && checkCount > 0 { return "无声测试已收到 \(checkCount)/30 包" }
        if paired && nearby { return "已连接手表，麦克风已关" }
        return radioStatus
    }
    private var checkID: UUID?
    private var received = Set<UInt64>()
    // Debug stream only. Emit no PCM, levels, text or device information.
    private let transportLog = OSLog(subsystem: "local.deskferry.mic.receiver", category: "Transport")
    private let radio = BluetoothReceiver()
    private let audio = AudioBridge()
    private let session = MicSession()
    private var clock: Task<Void,Never>?
    private var scheduled: ContinuousClock.Instant?
    private var retry: Task<Void, Never>?
    private var requested = false
    var restoring: Bool { audio.restoring }

    init() {
        radio.onStatus = { [weak self] in
            self?.radioStatus = $0
            self?.clearStandby()
            self?.sync()
        }
        radio.onSuspended = { [weak self] in
            guard let self else { return }
            self.ready = false
            self.waiting = true
            self.session.disconnect()
        }
        radio.onReady = { [weak self] in
            self?.waiting = false
            self?.ready = true
        }
        radio.onFailure = { [weak self] message in
            self?.endBluetooth()
            self?.problem = message
        }
        radio.onRequest = { [weak self] path, body in
            guard let self, self.ready else { throw MicError.offline }
            defer { self.sync() }
            return try self.session.receive(Request(path: path, body: body))
        }
        session.onStandby = { [weak self] in
            self?.lastStandby = ProcessInfo.processInfo.systemUptime
            self?.nearby = true
        }
        session.onProbe = { [weak self] id, index in
            guard let self else { return }
            if self.checkID != id { self.checkID = id; self.received.removeAll() }
            self.received.insert(index)
            self.checkCount = self.received.count
        }
        session.onFlush = { [weak self] in
            guard let self else { return }
            self.audio.flush(closed: self.session.streamClosed, gap: self.session.live)
            self.level = 0
            self.delivering = false
        }
        session.onAudio = { [weak self] data in
            guard let self, self.device else { return }
            if self.transportLog.isEnabled(type: .debug) {
                os_log("accepted", log: self.transportLog, type: .debug)
            }
            self.clearStandby()
            // A completed self-test no longer describes the current connection.
            if self.checkID != nil {
                self.checkID = nil
                self.checkCount = 0
                self.received.removeAll()
            }
            let routed = self.audio.push(data)
            guard self.device else { return }
            if self.delivering != routed { self.delivering = routed }
            let peak = data.withUnsafeBytes { bytes in
                stride(from: 0, to: bytes.count, by: 2).reduce(0) {
                    max($0, abs(Int(bytes.loadUnaligned(fromByteOffset: $1, as: Int16.self))))
                }
            }
            self.level = sqrt(Double(peak) / 32768)
        }
        audio.onNotice = { [weak self] message in self?.problem = message }
        audio.onFailure = { [weak self] error in
            self?.finish()
            self?.problem = "\(error)。请在手表点「结束」，并检查应用有无切到其他麦克风。"
        }
    }
    func createDevice() {
        problem = nil
        do {
            try audio.start()
            device = true
        } catch {
            audio.stop()
            problem = error.localizedDescription
        }
    }
    func enable() {
        requested = true
        if !device { createDevice() }
        guard device, !ready, !waiting else { return }
        problem = nil
        do {
            let saved = try Vault.load()
            try session.use(saved?.host == BLEWire.host ? saved?.secret : nil)
            waiting = true
            radioStatus = "正在启动蓝牙"
            radio.start()
            sync()
        } catch {
            endBluetooth()
            problem = error.localizedDescription
        }
    }
    func pair() {
        guard ready else { return }
        problem = nil
        session.beginPairing()
        sync()
    }
    func cancel() { session.cancelPairing(); sync() }
    func confirm() {
        do {
            try session.approve { try Vault.save(SavedPair(host: BLEWire.host, secret: $0)) }
            sync()
        } catch { problem = error.localizedDescription }
    }
    func forget() {
        clearStandby()
        checkCount = 0
        checkID = nil
        session.clear()
        sync()
        do { try Vault.remove() } catch { problem = error.localizedDescription }
    }
    private func clearStandby() {
        lastStandby = nil
        if nearby { nearby = false }
    }
    private func sync() {
        if let lastStandby, ProcessInfo.processInfo.systemUptime - lastStandby >= 13 {
            clearStandby()
        }
        if session.live != live { live = session.live }
        if session.pairing != pairing { pairing = session.pairing }
        if session.paired != paired { paired = session.paired }
        if session.code != code { code = session.code }
        scheduleCheck()
    }
    // No periodic wakeup while waiting for the watch. An existing earlier
    // deadline can re-evaluate a renewed stream instead of rearming per packet.
    private func scheduleCheck() {
        guard let delay = session.nextCheck(lastStandby: lastStandby) else {
            clock?.cancel()
            clock = nil
            scheduled = nil
            return
        }
        let next = ContinuousClock.now + max(.milliseconds(1), delay)
        if let scheduled, scheduled <= next { return }
        clock?.cancel()
        scheduled = next
        clock = Task { [weak self] in
            do { try await Task.sleep(until: next, tolerance: .milliseconds(5), clock: .continuous) }
            catch { return }
            guard let self, !Task.isCancelled, self.scheduled == next else { return }
            self.clock = nil
            self.scheduled = nil
            self.session.tick()
            self.sync()
        }
    }
    func startInBackground() {
        requested = true
        retry?.cancel()
        enable()
        guard !device else { return }
        // Core Audio may still be initializing at login. Retry only the
        // missing device, never ask for credentials or start recording here.
        retry = Task { [weak self] in
            for seconds in [2, 5, 10, 20, 40] {
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                guard let self, !Task.isCancelled, self.requested, !self.device else { return }
                self.enable()
                if self.device { return }
            }
        }
    }
    func sleep() {
        retry?.cancel()
        endBluetooth()
        audio.stop()
        device = false
    }
    func wake() {
        if requested && !ready && !waiting { startInBackground() }
    }
    private func endBluetooth() {
        clearStandby()
        clock?.cancel()
        clock = nil
        radio.stop()
        radioStatus = ""
        checkCount = 0
        checkID = nil
        session.clear()
        waiting = false
        ready = false
        sync()
    }
    func finish() {
        requested = false
        retry?.cancel()
        retry = nil
        endBluetooth()
        audio.stop()
        device = false
    }
}

@MainActor struct ReceiverView: View {
    @ObservedObject var model: DeskMic
    @State private var removing = false

    var title: String {
        if model.live { return "手表已接通" }
        if model.ready { return model.paired ? "等待手表开麦" : "等待配对" }
        if model.waiting { return "正在启动蓝牙" }
        return model.device ? "虚拟声卡已就绪" : "麦克风已关闭"
    }
    var tips: String {
        if model.live { return "在手表上点「结束」即可关麦。" }
        if model.waiting { return "正在准备蓝牙直连。" }
        if !model.ready { return "点「蓝牙接收」，手表打开后会自动连接。" }
        if model.paired {
            return model.nearby ? "在手表上点「开始」即可收音。" : "打开手表上的屏渡麦克风即可自动连接。"
        }
        return "在手表上点「蓝牙直连」，核对两端的数字。"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 15) {
                ZStack {
                    Circle().fill(model.live ? Color.orange : Color.accentColor).frame(width:52, height:52)
                    Image(systemName: model.live ? "waveform" : "applewatch")
                        .font(.system(size:25, weight:.medium)).foregroundStyle(.white)
                }
                VStack(alignment:.leading, spacing:5) {
                    Text(title).font(.title2.bold())
                    Text(tips).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    Label(AudioBridge.deviceName, systemImage:"mic.fill").font(.headline)
                    Spacer()
                    if !model.device {
                        Button("检查声卡") { model.createDevice() }
                    } else {
                        Text(model.live ? "正在收音" : "静音").foregroundStyle(model.live ? Color.orange : .secondary)
                    }
                }
                HStack(spacing: 3) {
                    ForEach(0..<40, id:\.self) { n in
                        Capsule().fill(model.live && Double(n) < model.level * 40 ? Color.orange : Color.secondary.opacity(0.16))
                            .frame(height: 13)
                    }
                }.accessibilityLabel("手表输入电平")
                Divider()
                HStack {
                    Label("蓝牙直连", systemImage:"applewatch")
                    Spacer()
                    Text(model.ready || model.waiting ? model.bluetoothDetail : "未开启")
                        .monospacedDigit()
                }
                if model.ready {
                    Divider()
                    if let code = model.code {
                        Text("仅在手表显示同一组数字时确认").font(.callout)
                        HStack {
                            Text(code).font(.system(size:28,weight:.semibold,design:.rounded)).monospacedDigit()
                            Spacer()
                            Button("取消") { model.cancel() }
                            Button("数字相同，配对") { model.confirm() }.buttonStyle(.borderedProminent)
                        }
                    } else if model.pairing {
                        HStack { Text("等待手表发起配对 · 限时 90 秒"); Spacer(); Button("取消") { model.cancel() } }
                    } else if model.paired {
                        HStack {
                            Label("已配对一块手表",systemImage:"checkmark.shield")
                            Spacer()
                            Button("解除配对") { removing = true }.disabled(model.live)
                        }
                    } else {
                        Button("允许手表配对") { model.pair() }.buttonStyle(.borderedProminent)
                    }
                }
            }
            .padding(16)
            .background(.quaternary.opacity(0.4),in: RoundedRectangle(cornerRadius:16))
            if let error = model.problem { Text(error).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true) }
            HStack(alignment:.center,spacing:14) {
                Text("手表开麦后自动切换输入，结束后恢复原麦克风。通话中的应用可能继续收音。也可在「声音 → 输入」手动选择。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:0)
                if !model.ready && !model.waiting {
                    Button("蓝牙接收") { model.enable() }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                } else {
                    Button("停止接收") { model.finish() }.controlSize(.large)
                }
            }
        }
        .padding(25).frame(width:475)
        .confirmationDialog("解除后需要重新核对两台设备",isPresented:$removing) {
            Button("解除配对",role:.destructive) { model.forget() }
        }
    }
}
