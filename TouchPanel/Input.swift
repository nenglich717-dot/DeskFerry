import AppKit
import Carbon

// The panel is bound to the one paired Sidecar session. Never fall back to
// NSScreen.main on disconnect, or to a different device of the same model.
struct SidecarScreen {
    let padID: CGDirectDisplayID
    let sourceID: CGDirectDisplayID
    let screen: NSScreen

    private static let manager: NSObject? = {
        guard dlopen("/System/Library/PrivateFrameworks/SidecarCore.framework/SidecarCore", RTLD_LAZY) != nil,
            let type = NSClassFromString("SidecarDisplayManager") as? NSObject.Type
        else { return nil }
        let shared = NSSelectorFromString("sharedManager")
        guard type.responds(to: shared) else { return nil }
        return type.perform(shared)?.takeUnretainedValue() as? NSObject
    }()

    static func find() -> SidecarScreen? {
        let current = NSSelectorFromString("connectedDevices")
        guard let mgr = manager, mgr.responds(to: current),
            let devices = mgr.perform(current)?.takeUnretainedValue() as? [NSObject],
            !devices.isEmpty
        else { return nil }
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Suihang/target")
        guard let text = try? String(contentsOf: file, encoding: .utf8),
            let wanted = UUID(uuidString: text.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return nil }
        let identifier = NSSelectorFromString("identifier")
        let config = NSSelectorFromString("configForDevice:")
        guard mgr.responds(to: config),
            let pad = devices.first(where: {
                $0.responds(to: identifier)
                    && ($0.perform(identifier)?.takeUnretainedValue() as? UUID) == wanted
            }),
            let cfg = mgr.perform(config, with: pad)?.takeUnretainedValue() as? NSObject,
            cfg.responds(to: NSSelectorFromString("displayID")),
            let id = (cfg.value(forKey: "displayID") as? NSNumber)?.uint32Value
        else { return nil }
        return resolve(id)
    }

    static func resolve(_ id: CGDirectDisplayID) -> SidecarScreen? {
        var list = [CGDirectDisplayID](repeating: 0, count: 32)
        var n: UInt32 = 0
        guard id != 0, CGGetOnlineDisplayList(32, &list, &n) == .success,
            list.prefix(Int(n)).contains(id), CGDisplayIsOnline(id) != 0
        else { return nil }
        let mirror = CGDisplayMirrorsDisplay(id)
        let source = mirror == kCGNullDirectDisplay ? id : mirror
        guard
            let screen = NSScreen.screens.first(where: {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
                    == source
            })
        else { return nil }
        return SidecarScreen(padID: id, sourceID: source, screen: screen)
    }

    var available: Bool {
        guard CGDisplayIsOnline(padID) != 0, CGDisplayIsAsleep(padID) == 0,
            CGDisplayIsOnline(sourceID) != 0,
            let session = CGSessionCopyCurrentDictionary() as? [String: Any],
            session[kCGSessionOnConsoleKey as String] as? Bool == true,
            session[kCGSessionLoginDoneKey as String] as? Bool == true,
            session[kCGSessionUserIDKey as String] as? UInt32 == getuid(),
            session["CGSSessionScreenIsLocked"] as? Bool != true
        else { return false }
        return true
    }
}

enum Stroke: Equatable {
    case key(UInt16, shift: Bool = false)
    case voice
    static let back = Stroke.key(51), enter = Stroke.key(36)
    static let left = Stroke.key(123), right = Stroke.key(124)
    static let down = Stroke.key(125), up = Stroke.key(126)

    var repeatable: Bool { [.left, .right, .up, .down, .back].contains(self) }
    var keyCode: UInt16 {
        switch self {
        case .voice: return UInt16(kVK_RightControl)
        case .key(let code, _): return code
        }
    }

    // Produce a complete modifier press/release, not the text "Ctrl", and
    // never hold a modifier while waiting for the second voice toggle.
    func pair() -> (CGEvent, CGEvent)? {
        guard let press = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
            let lift = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false)
        else { return nil }
        switch self {
        case .voice:
            press.type = .flagsChanged
            lift.type = .flagsChanged
            press.flags = CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | 0x2000)
            lift.flags = []
        case .key(_, let shift):
            for event in [press, lift] {
                var flags = event.flags.intersection([.maskNumericPad, .maskSecondaryFn])
                if shift { flags.insert(.maskShift) }
                event.flags = flags
            }
        }
        return (press, lift)
    }
}

struct PointerState {
    var target: CGPoint?
    mutating func nudge(_ delta: CGPoint, seconds: Double, bounds: CGRect, initial: CGPoint) {
        let p = target ?? initial
        let d = Layout.travel(delta: delta, seconds: seconds)
        target = Layout.point(CGPoint(x: p.x + d.x, y: p.y + d.y), inside: bounds)
    }
}

struct ClickSequence {
    let point: CGPoint
    let kind: TapKind
    func events() -> [CGEvent] {
        let right = kind == .secondary
        var batch = [CGEvent]()
        for ordinal in 1...(kind == .double ? 2 : 1) {
            guard
                let down = CGEvent(
                    mouseEventSource: nil, mouseType: right ? .rightMouseDown : .leftMouseDown,
                    mouseCursorPosition: point, mouseButton: right ? .right : .left),
                let up = CGEvent(
                    mouseEventSource: nil, mouseType: right ? .rightMouseUp : .leftMouseUp,
                    mouseCursorPosition: point, mouseButton: right ? .right : .left)
            else { return [] }
            for event in [down, up] {
                event.flags = []
                event.setIntegerValueField(.mouseEventButtonNumber, value: right ? 1 : 0)
                event.setIntegerValueField(.mouseEventClickState, value: Int64(ordinal))
                batch.append(event)
            }
        }
        return batch
    }
}

final class LocalEvents {
    private var pendingRelease: CGEvent?
    private var lastVoice: TimeInterval = -1
    var permission: Bool { CGPreflightPostEventAccess() }
    func release() {
        if let event = pendingRelease {
            pendingRelease = nil
            event.post(tap: .cghidEventTap)
        }
    }
    // The only caller is a visible local control. No network listener, global
    // input tap, arbitrary text argument, clipboard or stored keystrokes.
    func stroke(_ value: Stroke) {
        guard pendingRelease == nil, let (down, up) = value.pair() else { return }
        if value == .voice {
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastVoice > 0.28 else { return }
            lastVoice = now
            pendingRelease = up
            down.post(tap: .cghidEventTap)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.065) { [weak self] in self?.release() }
        } else {
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }
    func move(_ p: CGPoint) {
        guard pendingRelease == nil else { return }
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?
            .post(tap: .cghidEventTap)
    }
    func click(_ point: CGPoint, kind: TapKind) {
        guard pendingRelease == nil else { return }
        let batch = ClickSequence(point: point, kind: kind).events()
        if kind == .secondary, batch.count == 2 {
            move(point)
            let up = batch[1]
            pendingRelease = up
            batch[0].post(tap: .cghidEventTap)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.045) { [weak self] in
                guard let self, self.pendingRelease === up else { return }
                self.release()
            }
        } else {
            for event in batch { event.post(tap: .cghidEventTap) }
        }
    }
}
