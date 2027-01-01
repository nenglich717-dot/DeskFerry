import Foundation

// No speaker fallback. The first valid packet, never standby, requests a switch.
@MainActor final class AudioBridge {
    static let deviceName = "屏渡 · Apple Watch 麦克风"
    var onFailure: ((String) -> Void)?
    var onNotice: ((String) -> Void)?
    private let sink: DriverSink
    private let route: InputSwitch
    var restoring: Bool { route.writePending }
    private var open = false
    private var streaming = false
    private var recovery: Task<Void, Never>?
    private let grace: Duration

    convenience init() { self.init(sink: HALSink(), route: InputSwitch()) }
    init(sink: DriverSink, route: InputSwitch, grace: Duration = .milliseconds(1400)) {
        self.route = route
        self.sink = sink
        self.grace = grace
        route.onNotice = { [weak self] in self?.onNotice?($0) }
    }
    func start() throws {
        guard !open else { return }
        try sink.prepare()
        open = true
    }
    func push(_ pcm: Data) -> Bool {
        guard open else { return false }
        do {
            guard pcm.count == 3840 else { throw DriverFailure("手表音频数据不完整") }
            recovery?.cancel()
            recovery = nil
            if !streaming {
                _ = try sink.submit(nil) // test the specific driver before changing inputs
                streaming = true
                if let note = route.begin() { onNotice?(note) }
            }
            return try sink.submit(pcm)
        } catch {
            fail(error)
            return false
        }
    }
    func flush(closed: Bool, gap: Bool) {
        guard open, streaming else { return }
        do { _ = try sink.submit(nil) }
        catch { fail(error); return }
        if closed {
            restore()
        } else if !gap, recovery == nil {
            // A packet gap or renewed stream must not choose the USB mic for
            // a brief instant. Silence now, restore only on sustained loss.
            recovery = Task { [weak self, grace] in
                do { try await Task.sleep(for: grace) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.restore()
            }
        }
    }
    private func restore() {
        recovery?.cancel()
        recovery = nil
        streaming = false
        if let note = route.end() { onNotice?(note) }
    }
    private func fail(_ error: Error) {
        stop()
        onFailure?(error.localizedDescription)
    }
    func stop() {
        guard open else { return }
        open = false
        if streaming { _ = try? sink.submit(nil) }
        sink.close()
        restore()
    }
}
