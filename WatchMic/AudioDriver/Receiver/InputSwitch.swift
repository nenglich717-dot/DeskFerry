import CoreAudio
import Foundation

// The policy deals only in stable UIDs. Never persist or restore a numeric
// AudioObjectID, which HAL can recycle after a device disappears.
@MainActor protocol InputRouteBackend: AnyObject {
    func current() -> String?
    func eligible(_ uid: String) -> Bool
    func select(_ uid: String, ifCurrent: String) -> Bool
    func observe(_ change: @escaping @MainActor @Sendable () -> Void) -> (() -> Void)?
    func afterSettle(_ check: @escaping @MainActor @Sendable () -> Void)
}

@MainActor final class InputSwitch {
    static let deviceUID = "local.deskferry.watchmic.input"
    var onNotice: ((String) -> Void)?
    private let backend: InputRouteBackend
    private var active = false
    private enum Phase {
        case idle, selecting(String), selected(String), restoring(String)
    }
    private var phase = Phase.idle
    var writePending: Bool {
        switch phase {
        case .selecting, .restoring: return true
        default: return false
        }
    }
    private var generation: UInt = 0
    private var unsubscribe: (() -> Void)?
    private let selectError = "未能切到屏渡，请在「声音 → 输入」中手动选择。"
    private let restoreError = "未能恢复原麦克风，请在「声音 → 输入」中手动选择。"

    convenience init() { self.init(backend: SystemInputRoute()) }
    init(backend: InputRouteBackend) { self.backend = backend }

    // Call once on the first valid packet. Never fight an intervening user choice.
    @discardableResult func begin() -> String? {
        guard !active else { return nil }
        active = true
        guard case .idle = phase else { return nil } // finish an in-flight write first
        return takeOver()
    }

    @discardableResult func end() -> String? {
        guard active else { return nil }
        active = false
        return reconcile()
    }

    private func takeOver() -> String? {
        guard backend.eligible(Self.deviceUID) else { return selectError }
        guard let original = backend.current(), backend.eligible(original) else {
            return "无法确认原麦克风可恢复，已保留当前输入。需要时请手动选择屏渡。"
        }
        guard original != Self.deviceUID else { return nil }
        unsubscribe = backend.observe { [weak self] in
            guard let self else { return }
            if let warning = self.reconcile() { self.onNotice?(warning) }
        }
        guard unsubscribe != nil else { return selectError }
        phase = .selecting(original)
        guard backend.select(Self.deviceUID, ifCurrent: original) else {
            release()
            return selectError
        }
        return verifyWrite()
    }

    private func restore(_ original: String) -> String? {
        guard backend.eligible(original) else {
            release()
            return "原麦克风已不可用，未改选其他设备。请检查「声音 → 输入」。"
        }
        phase = .restoring(original)
        guard backend.select(original, ifCurrent: Self.deviceUID) else {
            release()
            return restoreError
        }
        return verifyWrite()
    }

    // HAL may acknowledge the request before the new default is visible.
    // A bounded second read complements notifications without sleeping on BLE's queue.
    private func verifyWrite() -> String? {
        generation &+= 1
        let request = generation
        backend.afterSettle { [weak self] in
            guard let self, self.generation == request else { return }
            if let warning = self.reconcile(deadline: true) { self.onNotice?(warning) }
        }
        return reconcile()
    }

    private func reconcile(deadline: Bool = false) -> String? {
        switch phase {
        case .idle:
            break
        case .selecting(let original):
            let input = backend.current()
            if input == Self.deviceUID {
                phase = .selected(original)
                if !active { return restore(original) } // stop while switch was pending
            } else if input != nil && input != original {
                release()
            } else if deadline {
                release()
                return selectError
            }
        case .selected(let original):
            guard let input = backend.current() else {
                if !active { release(); return restoreError }
                return nil
            }
            if input != Self.deviceUID { release() }
            else if !active { return restore(original) }
        case .restoring(let original):
            let input = backend.current()
            if input == original {
                release()
                if active { return takeOver() } // rapid stop/start
            } else if input != nil && input != Self.deviceUID {
                release()
            } else if deadline {
                release()
                return restoreError
            }
        }
        return nil
    }

    private func release() {
        generation &+= 1
        phase = .idle
        unsubscribe?()
        unsubscribe = nil
    }
}

@MainActor private final class SystemInputRoute: InputRouteBackend {
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private func address(_ key: UInt32, _ scope: UInt32 = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: key, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private func number(_ id: AudioObjectID, _ key: UInt32,
                        _ scope: UInt32 = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var a = address(key, scope)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr,
              size == MemoryLayout<UInt32>.size else { return nil }
        return value
    }
    private func uid(_ id: AudioObjectID) -> String? {
        guard id != kAudioObjectUnknown else { return nil }
        var a = address(kAudioDevicePropertyDeviceUID)
        var result: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: result))
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &result) == noErr,
              let value = result?.takeRetainedValue() as String?, !value.isEmpty else { return nil }
        return value
    }
    private func device(_ name: String) -> AudioObjectID? {
        var a = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var qualifier = name as CFString
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: id))
        let status = withUnsafePointer(to: &qualifier) {
            AudioObjectGetPropertyData(system, &a, UInt32(MemoryLayout<CFString>.size), $0, &size, &id)
        }
        guard status == noErr, uid(id) == name, number(id, kAudioDevicePropertyDeviceIsAlive) == 1,
              number(id, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeInput) == 1
        else { return nil }
        return id
    }
    func current() -> String? {
        guard let id = number(system, kAudioHardwarePropertyDefaultInputDevice) else { return nil }
        return uid(id)
    }
    func eligible(_ uid: String) -> Bool { device(uid) != nil }
    func select(_ target: String, ifCurrent expected: String) -> Bool {
        var a = address(kAudioHardwarePropertyDefaultInputDevice)
        guard var id = device(target), current() == expected else { return false }
        return AudioObjectSetPropertyData(system, &a, 0, nil, UInt32(MemoryLayout.size(ofValue: id)), &id) == noErr
    }
    func observe(_ change: @escaping @MainActor @Sendable () -> Void) -> (() -> Void)? {
        let object = system
        var a = address(kAudioHardwarePropertyDefaultInputDevice)
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            Task { @MainActor in change() }
        }
        guard AudioObjectAddPropertyListenerBlock(object, &a, .main, block) == noErr else { return nil }
        return { AudioObjectRemovePropertyListenerBlock(object, &a, .main, block) }
    }
    func afterSettle(_ check: @escaping @MainActor @Sendable () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: check)
    }
}
