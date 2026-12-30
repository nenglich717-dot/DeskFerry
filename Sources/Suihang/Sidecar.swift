// The SidecarCore selectors and transport values follow tsilenzio/sidecarctl (MIT).
// See Licenses/sidecarctl-MIT.txt. Never choose a new device from discovery order.
import Foundation
import CoreGraphics
import IOKit
import LinkCore

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

struct Pad {
    let object: NSObject
    let name: String
    let id: UUID
    init?(_ device: NSObject) {
        guard let value = device.readObject("identifier") as? UUID,
              let text = device.readObject("name") as? String else { return nil }
        object = device
        name = text
        id = value
    }
}

extension NSObject {
    func readObject(_ name: String) -> AnyObject? {
        let sel = NSSelectorFromString(name)
        guard responds(to: sel) else { return nil }
        return perform(sel)?.takeUnretainedValue()
    }
}

final class Sidecar {
    private let manager: NSObject
    init() throws {
        let shared = NSSelectorFromString("sharedManager")
        guard dlopen("/System/Library/PrivateFrameworks/SidecarCore.framework/SidecarCore", RTLD_LAZY) != nil,
              let type = NSClassFromString("SidecarDisplayManager") as? NSObject.Type,
              type.responds(to: shared),
              let value = type.perform(shared)?.takeUnretainedValue() as? NSObject,
              ["devices","connectedDevices","connectToDevice:completion:","disconnectFromDevice:completion:"]
                .allSatisfy({value.responds(to: NSSelectorFromString($0))}) else {
            throw Failure("系统随航接口不可用，请检查 macOS 版本。")
        }
        manager = value
    }
    private func list(_ key: String) -> [Pad] {
        let objects = manager.readObject(key) as? [NSObject] ?? []
        return objects.compactMap(Pad.init)
    }
    var nearby: [Pad] { list("devices") }
    var live: [Pad] { list("connectedDevices") }
    // The display may be a mirror target. CGDisplayIsActive is false in that
    // case even while the user is looking at a perfectly healthy desktop.
    func observation(_ pad: Pad?) -> SessionObservation {
        guard let pad else { return .absent }
        guard let screens = try? displays() else { return .unknown }
        guard let id = value(for:pad,key:"displayID")?.uint32Value, id != 0 else { return .noDisplay }
        let online = screens.contains(id) && CGDisplayIsOnline(id) != 0
            && CGDisplayPixelsWide(id) > 0 && CGDisplayPixelsHigh(id) > 0
            && identity(id) != .helper && identity(id) != .fallback
        return SessionObservation.observe(listed:true,displayOnline:online)
    }

    // Called with the session lock. Never send a disconnect if the display
    // recovered, the service is uncertain or a different iPad is in use.
    func retireStale(_ id: UUID) -> SessionObservation {
        let pads = live
        guard let pad = pads.first(where: { $0.id == id }) else { return .absent }
        let state = observation(pad)
        guard state == .noDisplay, pads.allSatisfy({$0.id == id}) else { return state }
        note("配对会话仍在但随航屏持续离线，申请结束旧会话")
        do { try send(.disconnect, pad:pad, wired:false, timeout:3) }
        catch { note("系统尚未确认结束旧会话") }
        for _ in 0..<10 {
            let current = observation(live.first(where:{$0.id == id}))
            if current == .absent || current == .online { return current }
            Thread.sleep(forTimeInterval:0.15)
        }
        return observation(live.first(where:{$0.id == id}))
    }
    func value(for pad: Pad, key: String) -> NSNumber? {
        let sel = NSSelectorFromString("configForDevice:")
        guard manager.responds(to: sel),
              let cfg = manager.perform(sel,with: pad.object)?.takeUnretainedValue() as? NSObject,
              cfg.responds(to: NSSelectorFromString(key)) else { return nil }
        return cfg.value(forKey:key) as? NSNumber
    }
    func report(_ pad: Pad) -> String {
        let transport = value(for:pad,key:"transport")?.intValue
        let route = transport == 2 ? "USB" : transport == 1 ? "Wi-Fi" : "系统选择"
        if let id = value(for:pad,key:"displayID")?.uint32Value, id != 0 {
            return "\(route)，\(CGDisplayPixelsWide(id))×\(CGDisplayPixelsHigh(id))，在线 \(CGDisplayIsOnline(id))，主屏 \(CGDisplayIsMain(id))"
        }
        return route
    }
    func probe() {
        let pads = nearby, current = live
        print("附近 \(pads.count) 台，已连接 \(current.count) 台，USB 检出 \(attachedByUSB())")
        for p in pads { print("可发现设备 \(p.name)") }
        for p in current { print("已连接 \(p.name) · \(report(p)) · \(observation(p))") }
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        print("在线显示器 \(count) 台")
    }

    private func send(_ action: Request, pad: Pad, wired: Bool, timeout: Int = 18) throws {
        let done = DispatchSemaphore(value: 0)
        var failure: NSError?
        let callback: @convention(block) (NSError?) -> Void = { err in failure = err; done.signal() }
        let configured = NSSelectorFromString("connectToDevice:withConfig:completion:")
        let setter = NSSelectorFromString("setTransport:")
        if action == .connect, wired, manager.responds(to: configured),
           let configType = NSClassFromString("SidecarDisplayConfig") as? NSObject.Type,
           configType.instancesRespond(to: setter) {
            let config = configType.init()
            typealias SetRoute = @convention(c) (AnyObject, Selector, Int64) -> Void
            unsafeBitCast(config.method(for: setter), to: SetRoute.self)(config, setter, 2)
            typealias Start = @convention(c) (AnyObject, Selector, AnyObject, AnyObject, AnyObject) -> Void
            unsafeBitCast(manager.method(for: configured), to: Start.self)(manager, configured, pad.object, config, callback as AnyObject)
        } else {
            let method = action == .connect ? "connectToDevice:completion:" : "disconnectFromDevice:completion:"
            _ = manager.perform(NSSelectorFromString(method), with: pad.object, with: callback)
        }
        guard done.wait(timeout: .now() + .seconds(timeout)) == .success else { throw Failure("随航响应超时，请确认 Mac 已登录、iPad 已解锁。") }
        if let failure { throw Failure("系统随航返回错误 \(failure.code)，请检查设备距离、接力和无线网络。") }
    }
    func apply(_ action: Request, id: UUID) throws -> String {
        let front = CGSessionCopyCurrentDictionary() as? [String:Any]
        guard front?[kCGSessionOnConsoleKey as String] as? Bool == true,
              front?[kCGSessionLoginDoneKey as String] as? Bool == true,
              front?[kCGSessionUserIDKey as String] as? UInt32 == getuid() else {
            throw Failure("请先在 Mac 上登录配对时的账户。")
        }
        if action == .connect, front?["CGSSessionScreenIsLocked"] as? Bool == true {
            throw Failure("请先解锁 Mac。")
        }
        var current = live
        if action == .connect, let old = current.first(where:{$0.id == id}) {
            var observed = observation(old)
            if observed != .online {
                // An explicit request can accelerate recovery. A transient mode
                // change or a paused but online session must never be reset.
                for _ in 0..<10 {
                    Thread.sleep(forTimeInterval:0.2)
                    observed = observation(live.first(where:{$0.id == id}))
                    if observed != .noDisplay { break }
                }
                if observed == .noDisplay { observed = retireStale(id) }
                guard observed == .absent || observed == .online else {
                    throw Failure("旧随航会话还未释放，已阻止重复创建。请稍后再点连接。")
                }
                current = live
            }
        }
        var pads = nearby
        if action == .connect && current.isEmpty {
            for _ in 0..<6 where !pads.contains(where: {$0.id == id}) {
                Thread.sleep(forTimeInterval: 0.4)
                pads = nearby
            }
        }
        let plan = Decision.plan(action, target: id, nearby: Set(pads.map(\.id)), active: Set(current.map(\.id)))
        switch plan {
        case .already:
            if action == .disconnect { return "随航已断开" }
            guard observation(current.first(where:{$0.id == id})) == .online else {
                throw Failure("还未确认原随航屏在线，请稍后重试。")
            }
            return "原随航屏在线，未重复创建会话"
        case .busy: throw Failure("另一台设备正在使用随航，已保留原连接。")
        case .missing: throw Failure("Mac 暂时找不到这台 iPad，请检查蓝牙、Wi-Fi 和接力。")
        case .connect, .disconnect:
            guard let target = (action == .connect ? pads : current).first(where: {$0.id == id}) else {
                throw Failure("未找到配对的 iPad。")
            }
            if action == .connect { try prepareScreen() }
            try send(action, pad:target, wired: action == .connect && attachedByUSB())
        }
        for _ in 0..<30 {
            let pad = live.first { $0.id == id }
            if action == .disconnect && pad == nil { return "随航已断开" }
            if action == .connect, let pad, observation(pad) == .online {
                // The headless worker is already alive. With a physical screen,
                // start the same worker only after a paired session is online.
                if try !displays().map(identity).contains(.helper) { try? notifySessionWorker() }
                return "随航已连接 · " + report(pad)
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw Failure("尚未确认随航显示器的状态，请检查 iPad 画面。")
    }
}

func attachedByUSB() -> Bool {
    var iterator: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else { return false }
    defer { IOObjectRelease(iterator) }
    while case let device = IOIteratorNext(iterator), device != 0 {
        defer { IOObjectRelease(device) }
        func prop(_ key: String) -> Any? {
            IORegistryEntryCreateCFProperty(device,key as CFString,kCFAllocatorDefault,0)?.takeRetainedValue()
        }
        if (prop("idVendor") as? NSNumber)?.intValue == 0x05ac,
           (prop("USB Product Name") as? String)?.hasPrefix("iPad") == true { return true }
    }
    return false
}
