import AVFoundation
import Combine
import Foundation
import WatchKit

// Process-local diagnostics. Callers pass fixed event labels, never audio,
// device identifiers, pairing values or system error descriptions.
@MainActor
final class MicTrace: ObservableObject {
    struct Event {
        let time: Date
        let message: String
    }

    static let shared = MicTrace()
    private let capacity = 20
    @Published private var ring = [Event]()
    private var next = 0

    private init() {}

    var newestFirst: [Event] {
        Array(ring[..<next].reversed()) + Array(ring[next...].reversed())
    }

    static func note(_ message: String) {
        shared.record(String(message.prefix(48)))
    }

    private func record(_ message: String) {
        let now = Date()
        if !ring.isEmpty {
            let last = ring[next == 0 ? ring.count - 1 : next - 1]
            if last.message == message, abs(now.timeIntervalSince(last.time)) < 30 { return }
        }
        let event = Event(time: now, message: message)
        if ring.count < capacity {
            ring.append(event)
        } else {
            ring[next] = event
            next = (next + 1) % capacity
        }
    }
}

// Each tap owns one converter, one unfinished packet and a small, lossy handoff.
// The tap never queues tasks or waits for the network. Nothing is written to disk.
private final class MicPackets: @unchecked Sendable {
    struct Frame: Sendable {
        let pcm: Data
        let created: TimeInterval
    }
    private let converter: AVAudioConverter
    private let output: AVAudioPCMBuffer
    private let sink: AsyncStream<Frame>.Continuation
    private let lock = NSLock()
    // Measure completed packets on the tap thread, independent of how quickly
    // the main actor can deliver them. Never hold this lock during conversion.
    private let heartbeatLock = NSLock()
    private var lastPacket: TimeInterval = 0
    var latestPacketTime: TimeInterval { heartbeatLock.withLock { lastPacket } }
    private let packetBytes = 1_920 * MemoryLayout<Int16>.stride // 120 ms
    private var pending = Data()
    private var lastInput: TimeInterval?

    init?(format: AVAudioFormat, sink: AsyncStream<Frame>.Continuation) {
        guard format.sampleRate > 0, format.channelCount > 0,
              let mono = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                       channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: format, to: mono),
              let output = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 8192) else { return nil }
        self.converter = converter
        self.output = output
        self.sink = sink
        pending.reserveCapacity(packetBytes)
    }

    // Install outside the main actor. The callback can arrive on an audio thread.
    func install(on input: AVAudioInputNode) throws {
        let frames = AVAudioFrameCount(converter.inputFormat.sampleRate * 0.12)
        #if compiler(>=6.4)
        if #available(watchOS 27.0, macOS 27.0, *) {
            try input.installAudioTap(onBus: 0, bufferSize: frames, format: nil) { [self] buffer, _ in
                consume(AVAudioPCMBuffer(copying: buffer))
            }
            return
        }
        #endif
        input.installTap(onBus: 0, bufferSize: frames, format: nil) { [self] buffer, _ in
            consume(buffer)
        }
    }

    func consume(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0, lock.try() else { return }
        defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        guard buffer.format == converter.inputFormat else { sink.finish(); return }
        if let lastInput, now - lastInput > 0.5 {
            pending.removeAll(keepingCapacity: true)
            converter.reset()
        }
        lastInput = now
        var consumed = false
        var error: NSError?
        output.frameLength = 0
        let status = converter.convert(to: output, error: &error) { _, state in
            guard !consumed else { state.pointee = .noDataNow; return nil }
            consumed = true
            state.pointee = .haveData
            return buffer
        }
        guard status != .error, status != .endOfStream, error == nil,
              let samples = output.int16ChannelData?[0] else { sink.finish(); return }
        // watchOS is little-endian. Copy bytes before the tap returns its buffer.
        let bytes = UnsafeRawBufferPointer(start: samples, count: Int(output.frameLength) * 2)
        var offset = 0
        while offset < bytes.count {
            let n = min(packetBytes - pending.count, bytes.count - offset)
            pending.append(contentsOf: bytes[offset..<(offset + n)])
            offset += n
            if pending.count == packetBytes {
                // The audio callback must never block on the watchdog.
                if heartbeatLock.try() {
                    lastPacket = now
                    heartbeatLock.unlock()
                }
                sink.yield(Frame(pcm: pending, created: now))
                pending.removeAll(keepingCapacity: true)
            }
        }
    }
}

@MainActor
final class MicCapture: ObservableObject {
    enum Phase { case idle, starting, recording }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var issue: String?
    private var generation: UInt = 0
    private var engine: AVAudioEngine?
    private var observers: [NSObjectProtocol] = []
    private var delivery: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private weak var link: WatchLink?
    private let session = AVAudioSession.sharedInstance()

    // This is called only by a foreground button. No scene or audio event
    // restarts the microphone, including an interruption-ended notification.
    func connect(_ link: WatchLink) {
        guard phase == .idle, link.paired, !link.testing,
              link.standbyReady,
              WKApplication.shared().applicationState == .active else { return }
        self.link = link
        issue = nil
        generation &+= 1
        let token = generation
        phase = .starting
        MicTrace.note("请求开麦")
        Task { [self] in
            let granted = await AVAudioApplication.requestRecordPermission()
            guard token == generation else { return }
            guard granted else { interrupt("请在设置中允许麦克风"); return }
            // Dismissing the system permission sheet can briefly leave the app inactive.
            for _ in 0..<12 where WKApplication.shared().applicationState == .inactive {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            guard token == generation else { return }
            guard link.paired, WKApplication.shared().applicationState == .active else {
                interrupt("回到手表后点开始")
                return
            }
            do {
                try session.setCategory(.record, mode: .default)
                try session.setActive(true)
                guard session.isInputAvailable else { interrupt("手表麦克风当前不可用"); return }
                let source = AVAudioEngine()
                let input = source.inputNode
                let hardware = input.inputFormat(forBus: 0)
                let format = input.outputFormat(forBus: 0)
                let pipe = AsyncStream<MicPackets.Frame>.makeStream(bufferingPolicy: .bufferingNewest(3))
                guard hardware.channelCount > 0, hardware.sampleRate > 0,
                      let packets = MicPackets(format: format, sink: pipe.continuation) else {
                    interrupt("音频格式暂不可用")
                    return
                }
                try packets.install(on: input)
                engine = source
                try source.start()
                observeInterruptions(token)
                link.onFailure = { [weak self] message in
                    guard let self, self.generation == token else { return }
                    self.interrupt(message, event: "传输启动失败")
                }
                phase = .recording
                let startedAt = ProcessInfo.processInfo.systemUptime
                MicTrace.note("开始收音")
                link.start()
                guard token == generation else { return }
                delivery = Task { [weak self] in
                    for await frame in pipe.stream {
                        guard let self, token == self.generation, !Task.isCancelled else { return }
                        let now = ProcessInfo.processInfo.systemUptime
                        guard now - frame.created < 0.42 else { continue }
                        link.send(frame.pcm, capturedAt: frame.created)
                    }
                    if let self, token == self.generation {
                        self.interrupt("音频已中断，请点开始", event: "音频采集流结束")
                    }
                }
                watchdog = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                        guard let self, token == self.generation else { return }
                        guard self.engine?.isRunning == true else {
                            self.interrupt("收音已中断，请点开始", event: "音频引擎已停止")
                            return
                        }
                        let now = ProcessInfo.processInfo.systemUptime
                        let latest = max(startedAt, packets.latestPacketTime)
                        if now - latest > 3 {
                            self.interrupt("收音已中断，请点开始", event: "采集超过 3 秒无新帧")
                            return
                        }
                    }
                }
            } catch {
                interrupt("无法开启麦克风，请稍后重试", event: "开麦失败（\((error as NSError).code)）")
            }
        }
    }

    private func observeInterruptions(_ token: UInt) {
        let center = NotificationCenter.default
        var events = [AVAudioSession.mediaServicesWereLostNotification,
                      AVAudioSession.mediaServicesWereResetNotification]
        #if compiler(>=6.4)
        if #available(watchOS 27.0, *) {
            events.append(AVAudioSession.didBecomeInactiveNotification)
        } else {
            events.append(AVAudioSession.interruptionNotification)
        }
        #else
        events.append(AVAudioSession.interruptionNotification)
        #endif
        observers = events.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                if name == AVAudioSession.interruptionNotification,
                   let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                   raw == AVAudioSession.InterruptionType.ended.rawValue { return }
                Task { @MainActor in
                    guard let self, self.generation == token else { return }
                    let event: String
                    switch name {
                    case AVAudioSession.mediaServicesWereLostNotification: event = "系统音频服务丢失"
                    case AVAudioSession.mediaServicesWereResetNotification: event = "系统音频服务重置"
                    case AVAudioSession.interruptionNotification: event = "系统打断录音"
                    default: event = "系统音频会话失活"
                    }
                    self.interrupt("录音被打断，请点开始", event: event)
                }
            }
        }
    }

    private func interrupt(_ reason: String, event: String? = nil) {
        MicTrace.note(event ?? reason)
        endSession()
        phase = .idle
        issue = reason
    }

    func stop() {
        endSession()
        phase = .idle
        issue = nil
    }

    private func endSession() {
        if phase == .recording { MicTrace.note("停止收音") }
        generation &+= 1
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        delivery?.cancel()
        delivery = nil
        watchdog?.cancel()
        watchdog = nil
        link?.onFailure = nil
        link?.stop()
        link = nil
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            self.engine = nil
        }
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }
}
