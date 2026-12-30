import Foundation
import CoreGraphics
import AppKit
import VirtualSupport
import LinkCore

let trigger = root.appendingPathComponent("display.signal")
func displays() throws -> [CGDirectDisplayID] {
    var ids = [UInt32](repeating: 0,count: 32)
    var n: UInt32 = 0
    guard CGGetOnlineDisplayList(32, &ids, &n) == .success else { throw Failure("无法读取当前显示器列表。") }
    return Array(ids.prefix(Int(n)))
}
func identity(_ id: CGDirectDisplayID) -> DisplayIdentity {
    DisplayIdentity(CGDisplayVendorNumber(id),CGDisplayModelNumber(id))
}

// The SSH request has a short lifetime. The logged-in receiver keeps the temporary
// display in its own process so closing the SSH channel cannot end this display.
func notifySessionWorker() throws {
    let f = open(trigger.path,O_WRONLY | O_CLOEXEC | O_NOFOLLOW)
    guard f >= 0 else { throw Failure("无法通知虚拟显示器进程。") }
    defer { close(f) }
    var byte: UInt8 = 1
    guard write(f,&byte,1) == 1 else { throw Failure("无法通知虚拟显示器进程。") }
}

func prepareScreen() throws {
    let initial = try displays().map(identity)
    guard DisplayIdentity.needsHelper(initial) else { return }
    try notifySessionWorker()
    note("检测到无实体屏，等待临时显示器")
    for _ in 0..<45 {
        RunLoop.current.run(until:Date().addingTimeInterval(0.15))
        let online = try displays()
        if online.contains(where:{identity($0) == .helper && CGDisplayIsActive($0) != 0}) {
            RunLoop.current.run(until:Date().addingTimeInterval(0.7))
            return
        }
        if !DisplayIdentity.needsHelper(online.map(identity)) && !online.map(identity).contains(.helper) {
            return
        }
    }
    throw Failure("临时显示器未就绪，请暂时接回显示器。")
}

final class DisplayRequestHandler {
    private var source: DispatchSourceFileSystemObject?
    private var child: Process?
    func listen() throws {
        let fd = open(trigger.path,O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW,0o600)
        guard fd >= 0 else { throw Failure("无法准备虚拟屏请求。") }
        let events = DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,eventMask:.write,queue:.main)
        events.setEventHandler { [weak self] in self?.handle() }
        events.setCancelHandler { close(fd) }
        source = events
        events.resume()
    }
    func handle() {
        if child?.isRunning == true { return }
        let job = Process()
        job.executableURL = executable
        job.arguments = ["hold-display"]
        job.standardInput = FileHandle.nullDevice
        job.standardOutput = FileHandle.nullDevice
        job.terminationHandler = { job in
            if job.terminationStatus != 0 { note("虚拟屏进程退出 \(job.terminationStatus)") }
        }
        do { try job.run(); child = job } catch { note("无法载入临时显示器") }
    }
    func stop() { if let child, child.isRunning { child.terminate() } }
}

// In a CLI a CFRunLoop alone does not deliver AppKit display change events.
private func processDisplayEvents(_ interval: TimeInterval) {
    let deadline = Date().addingTimeInterval(interval)
    while Date() < deadline,
          let event = NSApp.nextEvent(matching:.any,until:deadline,inMode:.default,dequeue:true) {
        NSApp.sendEvent(event)
    }
}

private func preferredDesktop() -> Desktop {
    let pref = UserDefaults(suiteName:"com.apple.sidecar.display")
    return Desktop(sidebar:pref?.object(forKey:"sidebarShown") as? Bool == true)
}

private func isPreferred(_ mode: CGDisplayMode, _ desktop: Desktop) -> Bool {
    desktop.matches(mode.width,mode.height,mode.pixelWidth,mode.pixelHeight)
}

// The same width and height can describe a low resolution mode. Only use 2x.
@discardableResult
private func selectDesktop(_ id: CGDirectDisplayID, desktop: Desktop) -> Bool {
    guard let current = CGDisplayCopyDisplayMode(id) else { return false }
    if isPreferred(current,desktop) { return true }
    let options = [kCGDisplayShowDuplicateLowResolutionModes:kCFBooleanTrue] as CFDictionary
    let modes = (CGDisplayCopyAllDisplayModes(id,options) as? [CGDisplayMode]) ?? []
    guard let match = modes.first(where:{ isPreferred($0,desktop) && $0.isUsableForDesktopGUI() }) else { return false }
    return CGDisplaySetDisplayMode(id,match,nil) == .success
}

func makeDisplay(desktop: Desktop) throws -> CGVirtualDisplay {
    _ = NSScreen.screens
    let descriptor = CGVirtualDisplayDescriptor()
    descriptor.queue = DispatchQueue.main
    descriptor.name = "Suihang · iPad"
    descriptor.vendorID = DisplayIdentity.helper.vendor
    descriptor.productID = DisplayIdentity.helper.product
    descriptor.serialNum = 1
    descriptor.sizeInMillimeters = CGSize(width:163,height:163 * CGFloat(desktop.height) / CGFloat(desktop.width))
    descriptor.maxPixelsWide = UInt32(desktop.pixelsWide)
    descriptor.maxPixelsHigh = UInt32(desktop.pixelsHigh)
    descriptor.terminationHandler = { _,_ in note("系统终止临时显示器"); exit(0) }
    guard let display = CGVirtualDisplay(descriptor:descriptor) else { throw Failure("系统拒绝创建临时显示器。") }
    let settings = CGVirtualDisplaySettings()
    settings.hiDPI = 1
    let native = desktop.nativeSidecar
    settings.modes = [CGVirtualDisplayMode(width:UInt32(desktop.pixelsWide),height:UInt32(desktop.pixelsHigh),refreshRate:60),
                      CGVirtualDisplayMode(width:UInt32(native.pixelsWide),height:UInt32(native.pixelsHigh),refreshRate:60),
                      CGVirtualDisplayMode(width:UInt32(desktop.width),height:UInt32(desktop.height),refreshRate:60),
                      CGVirtualDisplayMode(width:UInt32(native.width),height:UInt32(native.height),refreshRate:60)]
    guard display.apply(settings) else { throw Failure("系统拒绝临时显示模式。") }
    let id = display.displayID
    for _ in 0..<30 {
        processDisplayEvents(0.1)
        guard try displays().contains(id), CGDisplayCopyDisplayMode(id) != nil else { continue }
        _ = NSScreen.screens
        guard identity(id) == .helper else { throw Failure("临时显示器标识不匹配。") }
        if selectDesktop(id,desktop:desktop) { return display }
    }
    // If a future OS no longer exposes that size, keep the usable desktop.
    guard CGDisplayIsOnline(id) != 0 && identity(id) == .helper else { throw Failure("临时显示器未上线。") }
    note("未找到预计的高清模式，保留系统缩放")
    return display
}

private func mirror(_ copy: CGDirectDisplayID, source: CGDirectDisplayID) -> Bool {
    var config: CGDisplayConfigRef?
    guard CGBeginDisplayConfiguration(&config) == .success else { return false }
    // Reverse an existing mirror in one transaction, keeping the original if
    // WindowServer declines either half of the proposed configuration.
    if CGDisplayMirrorsDisplay(source) == copy,
       CGConfigureDisplayMirrorOfDisplay(config,source,kCGNullDirectDisplay) != .success {
        CGCancelDisplayConfiguration(config)
        return false
    }
    guard CGConfigureDisplayMirrorOfDisplay(config,copy,source) == .success else {
        CGCancelDisplayConfiguration(config)
        return false
    }
    guard CGCompleteDisplayConfiguration(config,.forAppOnly) == .success else { return false }
    processDisplayEvents(0.4)
    _ = try? displays()
    return CGDisplayMirrorsDisplay(copy) == source
}

private func configureDesktop(_ pad: CGDirectDisplayID, virtual: CGDirectDisplayID, desktop: Desktop) {
    // Only modify our own virtual screen and the paired iPad in a headless setup.
    func isolated() -> Bool {
        guard pad != 0, pad != virtual, let screens = try? displays(),
              screens.contains(pad), screens.contains(virtual), identity(virtual) == .helper else { return false }
        return screens.allSatisfy { $0 == pad || $0 == virtual || identity($0) == .fallback }
    }
    guard isolated() else { return }
    if CGDisplayMirrorsDisplay(pad) != virtual {
        // Only the helper can supply the larger 2x mode. If the OS refuses a
        // different mode during mirroring, first match Sidecar then scale up.
        if !mirror(pad,source:virtual), isolated(), CGDisplayMirrorsDisplay(pad) != virtual,
           CGDisplayMirrorsDisplay(virtual) != pad {
            selectDesktop(virtual,desktop:desktop.nativeSidecar)
            processDisplayEvents(0.4)
            if isolated(), !mirror(pad,source:virtual), isolated(),
               CGDisplayMirrorsDisplay(pad) != virtual, CGDisplayIsMain(pad) == 0 {
                _ = mirror(virtual,source:pad)
            }
        }
    }
    guard isolated() else { return }
    let source = CGDisplayMirrorsDisplay(pad) == virtual ? virtual : pad
    guard CGDisplayIsMain(source) != 0 else { note("未确认 iPad 主桌面"); return }
    let wanted = source == virtual ? desktop : desktop.nativeSidecar
    for _ in 0..<5 {
        guard isolated() else { return }
        _ = NSScreen.screens
        if let mode = CGDisplayCopyDisplayMode(source), isPreferred(mode,wanted) { break }
        if selectDesktop(source,desktop:wanted) { processDisplayEvents(0.4); break }
        processDisplayEvents(0.2)
    }
    guard isolated(), let mode = CGDisplayCopyDisplayMode(pad) else { return }
    let result = isPreferred(mode,desktop) ? "高清档已生效" : "保留系统可用档位"
    note("\(result) · iPad \(mode.width)×\(mode.height)，渲染 \(mode.pixelWidth)×\(mode.pixelHeight)")
}

func holdDisplay(smoke: Bool = false) throws {
    guard let owner = takeLock("worker.lock") else { return }
    defer { close(owner) }
    var retiring: Int32?
    defer { if let retiring { close(retiring) } }
    let initial = try displays().map(identity)
    let headless = DisplayIdentity.needsHelper(initial)
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    app.finishLaunching()
    let desktop = preferredDesktop()
    let display = smoke || headless ? try makeDisplay(desktop:desktop) : nil
    defer { withExtendedLifetime(display) {} }
    let id = display?.displayID
    if smoke, let id {
        processDisplayEvents(1)
        let mode = CGDisplayCopyDisplayMode(id)
        print("临时显示器在线", CGDisplayIsOnline(id), "尺寸", mode?.width ?? 0,mode?.height ?? 0,"物理像素",mode?.pixelWidth ?? 0,mode?.pixelHeight ?? 0)
        return
    }
    if headless { note("临时显示器就绪") }
    defer { if headless { note("临时显示器已释放") } }
    let manager = try Sidecar()
    guard let idWanted = try UUID(uuidString:String(contentsOf:pin,encoding:.utf8)) else { return }
    let start = ProcessInfo.processInfo.systemUptime
    var lifetime = SessionLifetime(start:start)
    var firstOnline: TimeInterval?
    var configured: CGDirectDisplayID?
    while true {
        processDisplayEvents(0.5)
        let now = ProcessInfo.processInfo.systemUptime
        let target = manager.live.first(where: { $0.id == idWanted })
        let sample = manager.observation(target)
        let action = lifetime.update(sample,at:now)
        if sample == .online, let target {
            if firstOnline == nil {
                firstOnline = now
                note(headless ? "无屏随航会话已建立" : "实体屏随航会话已建立")
            }
            if let id, now - (firstOnline ?? now) >= 0.8,
               let pad = manager.value(for:target,key:"displayID")?.uint32Value,
               pad != 0, pad != configured {
                configureDesktop(pad,virtual:id,desktop:desktop)
                configured = pad
            }
        } else if sample == .absent {
            firstOnline = nil
            configured = nil
        }
        guard action != .keep else { continue }
        // A connection already being opened must get its entire setup interval.
        guard let lock = takeLock("session.lock") else { continue }
        var confirmed = manager.observation(manager.live.first(where:{ $0.id == idWanted }))
        if action == .retireStale && confirmed == .noDisplay {
            confirmed = manager.retireStale(idWanted)
        }
        if confirmed == .absent || (confirmed == .noDisplay && action == .retireStale) {
            retiring = lock
            note(confirmed == .absent ? "会话已结束，释放本次资源" : "系统仍报旧会话，回收本地资源并等待下次主动请求")
            return
        }
        close(lock)
        _ = lifetime.update(confirmed,at:ProcessInfo.processInfo.systemUptime)
    }
}
