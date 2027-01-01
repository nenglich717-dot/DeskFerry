import AVFoundation
import Combine
import Foundation
import WatchKit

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
    private var lastFrame: TimeInterval = 0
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
                    self.interrupt(message)
                }
                phase = .recording
                link.start()
                guard token == generation else { return }
                lastFrame = ProcessInfo.processInfo.systemUptime
                delivery = Task { [weak self] in
                    for await frame in pipe.stream {
                        guard let self, token == self.generation, !Task.isCancelled else { return }
                        let now = ProcessInfo.processInfo.systemUptime
                        guard now - frame.created < 0.42 else { continue }
                        self.lastFrame = now
                        link.send(frame.pcm)
                    }
                    if let self, token == self.generation { self.interrupt("音频已中断，请点开始") }
                }
                watchdog = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                        guard let self, token == self.generation else { return }
                        if self.engine?.isRunning != true || ProcessInfo.processInfo.systemUptime - self.lastFrame > 3 {
                            self.interrupt("收音已中断，请点开始")
                            return
                        }
                    }
                }
            } catch {
                interrupt("无法开启麦克风，请稍后重试")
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
                    self.interrupt("录音被打断，请点开始")
                }
            }
        }
    }

    private func interrupt(_ reason: String) {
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
