import Foundation

// No call to InputSwitch() here. All HAL operations including notifications
// and the verification deadline are replaced by this deterministic fake.
@MainActor private final class FakeInput: InputRouteBackend {
    var selected: String? = "usb"
    var valid = Set(["usb", "other", InputSwitch.deviceUID])
    var writes = [String]()
    var refuse = false
    var delayed = false
    var listen = true
    var race: String?
    var notification: (@MainActor @Sendable () -> Void)?
    var timers: [@MainActor @Sendable () -> Void] = []
    var warnings = [String]()
    func current() -> String? { selected }
    func eligible(_ uid: String) -> Bool { valid.contains(uid) }
    func select(_ uid: String, ifCurrent expected: String) -> Bool {
        if let race { selected = race }
        guard selected == expected, eligible(uid), !refuse else { return false }
        writes.append(uid)
        if !delayed { selected = uid }
        return true
    }
    func observe(_ change: @escaping @MainActor @Sendable () -> Void) -> (() -> Void)? {
        guard listen else { return nil }
        notification = change
        return { [weak self] in self?.notification = nil }
    }
    func afterSettle(_ check: @escaping @MainActor @Sendable () -> Void) { timers.append(check) }
    func change(_ device: String?) { selected = device; notification?() }
    func settle() { while !timers.isEmpty { timers.removeFirst()() } }
    func makeSwitch() -> InputSwitch {
        let policy = InputSwitch(backend: self)
        policy.onNotice = { [weak self] in self?.warnings.append($0) }
        return policy
    }
}

@main struct SwitchTests {
    @MainActor static func main() {
        let mic = InputSwitch.deviceUID
        do {
            let fake = FakeInput(), policy = fake.makeSwitch()
            precondition(policy.end() == nil && fake.writes.isEmpty)
            precondition(policy.begin() == nil && policy.begin() == nil)
            precondition(fake.selected == mic && fake.writes == [mic])
            precondition(policy.end() == nil && policy.end() == nil)
            fake.settle()
            precondition(fake.writes == [mic, "usb"] && fake.notification == nil && fake.warnings.isEmpty)
            fake.selected = mic
            precondition(policy.begin() == nil && policy.end() == nil)
            precondition(fake.writes == [mic, "usb"] && fake.selected == mic)
        }
        for fault in 0..<6 {
            let fake = FakeInput(), policy = fake.makeSwitch()
            switch fault {
            case 0: fake.valid.remove(mic)
            case 1: fake.valid.remove("usb")
            case 2: fake.selected = nil
            case 3: fake.refuse = true
            case 4: fake.race = "other"
            default: fake.listen = false
            }
            precondition(policy.begin() != nil)
            fake.change(mic)
            precondition(policy.end() == nil && fake.writes.isEmpty && fake.notification == nil)
        }
        print("OK · 模拟默认输入切换与恢复、重复调用、手动预选、无资格、无输入、设置失败及并发改选")
        do {
            let fake = FakeInput(), policy = fake.makeSwitch()
            policy.begin()
            fake.change("other")
            fake.change(mic)
            policy.begin()
            policy.end()
            precondition(fake.writes == [mic] && fake.selected == mic)
            fake.selected = "usb"
            policy.begin()
            fake.selected = "other" // even if change notification is missed, check before restoring
            policy.end()
            precondition(fake.writes == [mic, mic] && fake.selected == "other")
        }
        for fault in 0..<4 {
            let fake = FakeInput(), policy = fake.makeSwitch()
            policy.begin()
            switch fault {
            case 0: fake.valid.remove("usb")
            case 1: fake.refuse = true
            case 2: fake.selected = nil
            default: fake.race = "other"
            }
            precondition(policy.end() != nil && fake.writes == [mic] && fake.notification == nil)
        }
        print("OK · 手动选择优先、原设备消失时不乱选、恢复前复核")
        do {
            let fake = FakeInput(), policy = fake.makeSwitch()
            fake.delayed = true
            policy.begin()
            policy.end()
            precondition(fake.writes == [mic])
            fake.change(mic)
            precondition(fake.writes == [mic, "usb"])
            policy.begin()
            fake.change("usb")
            precondition(fake.writes == [mic, "usb", mic])
            fake.selected = mic
            fake.settle() // missed notification, plus two stale callbacks
            fake.delayed = false
            policy.end()
            fake.settle()
            precondition(fake.selected == "usb" && fake.warnings.isEmpty && fake.notification == nil)
        }
        do {
            let fake = FakeInput(), policy = fake.makeSwitch()
            fake.delayed = true
            policy.begin()
            fake.settle()
            precondition(fake.warnings.count == 1 && fake.notification == nil)
            fake.change(mic) // user picks device manually after timed-out switch
            policy.end()
            precondition(fake.writes == [mic])
            fake.selected = "usb"
            policy.begin()
            fake.change(mic)
            policy.end()
            fake.settle()
            precondition(fake.warnings.count == 2 && fake.notification == nil)
        }
        print("OK · 延迟生效、提前结束、快速重开、丢失通知、超时与旧回调隔离，全程仅用模拟设备")
    }
}
