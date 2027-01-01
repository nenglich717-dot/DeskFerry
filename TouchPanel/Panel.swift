import AppKit
import ApplicationServices
import QuartzCore

/// One paired session, two movable edge targets and one set of accessory windows.
/// No covering window is needed for the empty space between the panels.
final class PanelController: NSObject, NSApplicationDelegate {
    private let edgeWindows: [Side: FloatingPanel] = [
        .left: FloatingPanel(name: "左侧入口", z: 2), .right: FloatingPanel(name: "右侧入口", z: 2),
    ]
    private let tools: [Part: FloatingPanel] = [
        .pad: FloatingPanel(name: "触控板"), .editing: FloatingPanel(name: "编辑键"),
        .keyboard: FloatingPanel(name: "键盘"),
    ]
    private let hub = FloatingPanel(name: "语音快捷键", z: 1)
    private let sight = FloatingPanel(name: "定位", z: 3)
    private let note = FloatingPanel(name: "触控提示", z: 4)
    private let ring = AimView(frame: CGRect(x: 0, y: 0, width: Layout.ringBox, height: Layout.ringBox))
    private var link: SidecarScreen?
    private let events = LocalEvents()
    private var state = PanelState()
    private var frames: Frames?
    private var pointer = PointerState()
    private var lastPoint = CGPoint.zero
    private var lastTime = 0.0
    private var timer: Timer?
    private var attachment = Attachment()
    private var anchors = EdgeAnchors(.standard)
    private var drag: PanelDrag?
    private var suspended = true
    private var checking = false
    private var requested = false
    private var previouslyAllowed = false
    private var area = CGRect.zero
    private var report = ""
    private var generation = 0
    private var notificationToken = 0
    private var switchingLanguage = false
    private var all: [FloatingPanel] { [hub, sight, note] + Array(edgeWindows.values) + Array(tools.values) }

    // Transient UI readiness only. No event data, pointer locations, keystrokes or audio.
    private func announce(_ text: String) {
        guard text != report else { return }
        report = text
        print(text)
        fflush(stdout)
    }
    private func ready() {
        let side = state.side?.rawValue ?? "folded"
        let parts = Part.allCases.filter { tools[$0]?.isVisible == true }.map(\.rawValue)
        let edges = edgeWindows.values.filter(\.isVisible).count
        let count = hub.isVisible ? 1 : 0
        announce(
            "panel \(side) hubs=\(count) edges=\(edges) parts=\(parts.joined(separator:",")) allowed=\(events.permission) active=\(NSApp.isActive)"
        )
    }
    func applicationDidFinishLaunching(_ n: Notification) {
        announce("login " + Login.configure())
        sight.ignoresMouseEvents = true
        note.ignoresMouseEvents = true
        sight.contentView = ring
        previouslyAllowed = events.permission
        announce("panel idle")
        check()
        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in self?.check() }
        timer.tolerance = 0.25
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        NotificationCenter.default.addObserver(
            self, selector: #selector(reflow),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(reflow),
            name: NSWorkspace.didWakeNotification, object: nil)
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Re-opening the file may reveal the controls but must not reset an active layout.
        if state.side == nil, !suspended { performAction(.edge(.right)) }
        return false
    }
    func applicationWillTerminate(_ n: Notification) {
        timer?.invalidate()
        timer = nil
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        events.release()
        all.forEach { $0.orderOut(nil) }
        announce("panel stopped")
    }
    @objc private func reflow() { check() }
    private func check() {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        let next = SidecarScreen.find()
        let available =
            next?.available == true && (next?.screen.frame.width ?? 0) >= 760
            && (next?.screen.visibleFrame.height ?? 0) >= 414
        let previousID = attachment.display
        let change = attachment.observe(
            next?.padID, available: available, now: ProcessInfo.processInfo.systemUptime)
        switch change {
        case .idle: return
        case .hide:
            suspend(reset: previousID != attachment.display)
            return
        case .detach:
            suspend(reset: true)
            return
        case .attach, .resume, .refresh: break
        }
        guard let next else { return }
        if change == .attach {
            drag = nil
            state = PanelState()
            pointer.target = nil
        }
        let previous = link
        link = next
        if change != .refresh || suspended || next.screen.visibleFrame != area
            || frames?.screen != next.screen.frame || next.sourceID != previous?.sourceID
        {
            suspended = false
            area = next.screen.visibleFrame
            render()
        }
        if events.permission != previouslyAllowed {
            previouslyAllowed = events.permission
            if previouslyAllowed { message("触控已就绪") }
        }
        ready()
    }
    private func suspend(reset: Bool) {
        suspended = true
        generation += 1
        drag?.cancel(state: &state, anchors: &anchors)
        drag = nil
        events.release()
        pointer.target = nil
        all.forEach { $0.orderOut(nil) }
        if reset {
            state = PanelState()
            link = nil
            frames = nil
            for window in Array(tools.values) + Array(edgeWindows.values) + [hub, note] {
                window.contentView = nil
            }
            announce("panel idle")
        } else {
            announce("panel suspended")
        }
    }

    private func put(_ window: FloatingPanel, _ surface: NSView, _ frame: CGRect, from: CGPoint = .zero) {
        window.contentView = nil
        window.setFrame(frame, display: false)
        window.contentView = surface
        if from != .zero, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            surface.wantsLayer = true
            let translate = CABasicAnimation(keyPath: "transform.translation")
            translate.fromValue = NSValue(point: from)
            translate.toValue = NSValue(point: .zero)
            translate.duration = 0.14
            translate.timingFunction = CAMediaTimingFunction(name: .easeOut)
            surface.layer?.add(translate, forKey: "entry")
        }
        window.orderFrontRegardless()
    }
    private func render(from last: PanelState? = nil) {
        guard let link, link.available, !suspended else { return }
        let screen = link.screen.frame
        drag?.cancel(state: &state, anchors: &anchors)
        drag = nil
        let f = Frames(screen: screen, visible: area, state: state, anchors: anchors)
        frames = f
        generation += 1
        let token = generation
        let issue: (Op) -> Void = { [weak self] op in
            guard let self, token == self.generation, !self.suspended else { return }
            self.performAction(op)
        }
        note.orderOut(nil)
        for side in Side.allCases {
            guard let w = edgeWindows[side], let r = f.edges[side] else { continue }
            let edge = Edge(side: side, active: side == state.side, size: r.size, run: issue)
            edge.sliding = { [weak self] phase, delta in
                guard let self, token == self.generation else { return }
                self.move(.edge(side), phase, delta)
            }
            put(w, edge, r)
        }
        for part in Part.allCases where !state.parts.contains(part) {
            tools[part]?.orderOut(nil)
            tools[part]?.contentView = nil
        }
        guard let side = state.side, let voice = f.hub else {
            pointer.target = nil
            sight.orderOut(nil)
            hub.orderOut(nil)
            hub.contentView = nil
            ready()
            return
        }
        let switched = last?.side != side
        let offset: CGFloat = side == .right ? 26 : -26
        put(
            hub, VoiceHub(side: side, parts: state.parts, run: issue), voice,
            from: switched ? CGPoint(x: offset, y: 0) : .zero)
        for part in Part.allCases {
            guard let window = tools[part], let r = f.pieces[part] else { continue }
            let surface: TouchView
            var start = CGPoint.zero
            let entering = last?.parts.contains(part) != true
            switch part {
            case .pad:
                let plate = PointerPlate(size: r.size, run: issue)
                let pad = plate.pad
                pad.touched = (window.contentView as? PointerPlate)?.pad.touched ?? false
                pad.panned = { [weak self, weak pad] phase, delta in
                    guard let self, let pad, self.generation == token else { return }
                    self.pan(pad, phase, delta)
                }
                surface = plate
                if entering { start.y = 16 }
            case .editing:
                surface = EditorKeys(run: issue)
                if entering { start.y = -16 }
            case .keyboard:
                let board = Typeboard(
                    width: r.width, height: state.boardHeight, shift: state.shifted, run: issue)
                board.sliding = { [weak self, weak board] phase, delta in
                    guard let self, let board, token == self.generation else { return }
                    self.move(board.dragTarget, phase, delta)
                }
                surface = board
                if entering { start.x = offset }
            }
            put(window, surface, r, from: switched ? CGPoint(x: offset, y: 0) : start)
        }
        if state.parts.contains(.pad) {
            if let p = pointer.target {
                pointer.target = Layout.point(p, inside: screen)
            } else {
                pointer.target = f.initialAim(NSEvent.mouseLocation)
            }
            showAim()
        } else {
            pointer.target = nil
            sight.orderOut(nil)
        }
        ready()
    }

    /// Keep the recognizers and their views alive while the finger is down.
    /// Rebuilding the window content mid-pan would cancel the ongoing drag.
    private func move(_ target: MovingPart, _ phase: NSGestureRecognizer.State, _ delta: CGPoint) {
        guard let f = frames, !suspended else { return }
        if phase == .began {
            guard drag == nil else { return }
            drag = PanelDrag(target, frames: f, state: state, anchors: anchors)
        }
        guard var current = drag, current.target == target else { return }
        let cancelled = phase == .failed || phase == .cancelled
        let finish = cancelled || phase == .ended
        if cancelled {
            current.cancel(state: &state, anchors: &anchors)
        } else {
            current.update(delta, screen: f.screen, state: &state, anchors: &anchors)
        }
        drag = finish ? nil : current
        if phase == .ended, let other = current.openAfterSwipe(delta: delta, state: state) {
            performAction(.edge(other))
            return
        }
        let next = Frames(screen: f.screen, visible: area, state: state, anchors: anchors)
        func place(_ window: FloatingPanel?, _ frame: CGRect?) {
            guard let window, let frame, window.isVisible, window.frame != frame else { return }
            if window.frame.size != frame.size {
                window.setFrame(frame, display: true)
            } else {
                window.setFrameOrigin(frame.origin)
            }
        }
        for s in Side.allCases { place(edgeWindows[s], next.edges[s]) }
        place(hub, next.hub)
        for part in Part.allCases { place(tools[part], next.pieces[part]) }
        frames = next
        guard phase == .ended else { return }
        switch target {
        case .edge(let side):
            if current.axis == .vertical, let r = next.edges[side] {
                anchors[side] = Layout.fraction(CGPoint(x: r.midX, y: r.midY), of: next.screen).y
                anchors.save(side, in: .standard)
            }
        case .keyboard, .resize:
            if let r = next.pieces[.keyboard] {
                state.boardCenter = Layout.fraction(CGPoint(x: r.midX, y: r.midY), of: next.screen)
            }
        }
    }

    private func showAim() {
        guard let p = pointer.target, state.parts.contains(.pad), !suspended else { return }
        let side = Layout.ringBox
        sight.setFrame(CGRect(x: p.x - side / 2, y: p.y - side / 2, width: side, height: side), display: true)
        if !sight.isVisible { sight.orderFrontRegardless() }
    }
    private func message(_ text: String) {
        guard let f = frames, !suspended else { return }
        notificationToken += 1
        let token = notificationToken
        let view = Note(text)
        let pos = CGRect(
            x: f.screen.midX - view.frame.width / 2, y: area.maxY - 50,
            width: view.frame.width, height: view.frame.height)
        put(note, view, pos)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if self?.notificationToken == token { self?.note.orderOut(nil) }
        }
    }

    private func permitted(requestIfMissing: Bool = true, language: Bool = false) -> Bool {
        guard let l = link, !suspended, l.available, hub.isVisible,
            CGDisplayMirrorsDisplay(l.padID) == (l.padID == l.sourceID ? 0 : l.sourceID)
        else { return false }
        guard events.permission else {
            message("请在隐私与安全中允许随航触控")
            if requestIfMissing && !requested {
                requested = true
                _ = CGRequestPostEventAccess()
            }
            return false
        }
        let live = CGEventSource.flagsState(.combinedSessionState)
        let modifiers = live.intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift])
        // A synthetic Ctrl+Option with no device-side flags can outlive a
        // previous switch. Only that same chord may complete its release.
        if language, modifiers == [.maskAlternate, .maskControl], live.rawValue & 0xff == 0 { return true }
        guard modifiers.subtracting(language ? [] : [.maskShift]).isEmpty else {
            message("请先松开键盘修饰键")
            return false
        }
        return true
    }
    private func performAction(_ op: Op) {
        guard drag == nil else { return }
        let last = state
        switch op {
        case .edge(let side): state.touchEdge(side)
        case .toggle(let part): state.toggle(part)
        case .shift: state.shifted.toggle()
        case .language:
            guard !switchingLanguage, state.parts.contains(.keyboard), permitted(language: true),
                let editor = NSWorkspace.shared.frontmostApplication else { return }
            if state.shifted {
                state.shifted = false
                render(from: last)
            }
            switchingLanguage = true
            let token = generation
            KeyboardLanguage.toggle(allow: { [weak self] in
                guard let self, self.generation == token, self.drag == nil, !editor.isTerminated,
                    NSWorkspace.shared.frontmostApplication == editor else { return false }
                return self.permitted(requestIfMissing: false, language: true)
            }, finish: { [weak self] result in
                guard let self else { return }
                self.switchingLanguage = false
                if self.generation == token { self.message(result) }
            })
            return
        case .moveBoard:
            state.boardCenter = nil
            state.boardHeight = state.boardHeight == .top ? .bottom : .top
        case .stop:
            NSApp.terminate(nil)
            return
        case .key(let value):
            guard !switchingLanguage, permitted() else { return }
            events.stroke(value)
            if state.shifted, case .key(_, true) = value { state.shifted = false } else { return }
        case .click(let kind):
            guard let f = frames, let link, state.parts.contains(.pad), permitted(),
                let target = pointer.target
            else { return }
            guard f.clear(target) else {
                message("请移动圆点，或点对侧换边")
                return
            }
            let cg = Layout.cgPoint(target, appFrame: f.screen, display: CGDisplayBounds(link.sourceID))
            if kind == .secondary {
                // Let Sidecar finish the button's direct-touch stream before
                // posting the independent mouse action at the saved target.
                let token = generation
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
                    guard let self, self.generation == token, self.pointer.target == target,
                        self.frames?.clear(target) == true, self.drag == nil, self.permitted()
                    else { return }
                    self.events.click(cg, kind: .secondary)
                }
            } else {
                events.click(cg, kind: kind)
            }
            ring.flash = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.ring.flash = false }
            return
        }
        render(from: last)
    }
    private func pan(_ pad: PadView, _ phase: NSGestureRecognizer.State, _ p: CGPoint) {
        guard let f = frames, let link, !suspended else { return }
        if phase == .cancelled || phase == .failed {
            pad.tracking = false
            return
        }
        guard phase == .began || phase == .changed || phase == .ended else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if phase == .began {
            lastTime = now - 0.035
            lastPoint = .zero
            pad.tracking = true
            pad.touched = true
        }
        guard pad.tracking else { return }
        let delta = CGPoint(x: p.x - lastPoint.x, y: p.y - lastPoint.y)
        pointer.nudge(
            delta, seconds: now - lastTime, bounds: f.screen,
            initial: CGPoint(x: f.screen.midX, y: f.screen.midY))
        lastTime = now
        lastPoint = p
        showAim()
        if phase == .ended {
            pad.tracking = false
            guard let q = pointer.target, f.clear(q), permitted(requestIfMissing: false) else { return }
            events.move(Layout.cgPoint(q, appFrame: f.screen, display: CGDisplayBounds(link.sourceID)))
        }
    }
}
