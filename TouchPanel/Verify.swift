import AppKit

// Test-only. No window is shown, and input is never posted to the system.
func verifyPanel() throws {
    NSApp.finishLaunching()
    let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let sizes = [
        CGSize(width: 1176, height: 768), CGSize(width: 1051, height: 686),
        CGSize(width: 902, height: 589), CGSize(width: 852, height: 589),
    ]
    let shifts = [CGPoint.zero, CGPoint(x: -1476, y: 132), CGPoint(x: 383, y: -220)]
    verifyMovement(sizes: sizes, shifts: shifts)
    verifyKeyboardSettings()
    var checked = 0
    for size in sizes {
        for origin in shifts {
            let screen = CGRect(origin: origin, size: size)
            let visible = screen.insetBy(dx: 0, dy: 40)
            for side in Side.allCases {
                let other: Side = side == .left ? .right : .left
                let dx: CGFloat = side == .right ? -1 : 1
                precondition(Layout.opens(CGPoint(x: dx * 26, y: 5), side: side))
                precondition(!Layout.opens(CGPoint(x: -dx * 26, y: 0), side: side))
                precondition(!Layout.opens(CGPoint(x: dx * 7, y: 120), side: side))
                for mask in 0..<8 {
                    for boardHeight: BoardHeight in [.middle, .top, .bottom] {
                        var s = PanelState()
                        let closed = Frames(screen: screen, visible: visible, state: s)
                        precondition(closed.hub == nil && closed.interactive.count == 2)
                        s.touchEdge(side)
                        precondition(s.parts.isEmpty)
                        for (i, k) in Part.allCases.enumerated() where mask & (1 << i) != 0 { s.toggle(k) }
                        if s.parts.contains(.keyboard) {
                            s.shifted = true
                            s.boardHeight = boardHeight
                        }
                        let saved = s
                        let a = Frames(screen: screen, visible: visible, state: s)
                        precondition(a.interactive.count == s.parts.count + 3)
                        let openSide = a.hub!
                        for (i, r) in a.interactive.enumerated() {
                            precondition(screen.contains(r))
                            if !a.edges.values.contains(r) { precondition(visible.contains(r)) }
                            precondition(!a.clear(CGPoint(x: r.midX, y: r.midY)))
                            for other in a.interactive.dropFirst(i + 1) { precondition(!other.intersects(r)) }
                        }
                        let aim = a.initialAim(CGPoint(x: openSide.midX, y: openSide.midY))
                        precondition(a.clear(aim))
                        if let pad = a.pieces[.pad] { precondition(pad.minY > openSide.maxY) }
                        if let edit = a.pieces[.editing] { precondition(edit.maxY < openSide.minY) }
                        if let keys = a.pieces[.keyboard] {
                            precondition(side == .right ? keys.maxX < openSide.minX : keys.minX > openSide.maxX)
                        }
                        s.touchEdge(other)
                        precondition(
                            s.parts == saved.parts && s.shifted == saved.shifted
                                && s.boardHeight == saved.boardHeight)
                        let b = Frames(screen: screen, visible: visible, state: s)
                        precondition(b.edges == a.edges && b.hub!.midX + openSide.midX == screen.midX * 2)
                        for (k, r) in a.pieces { precondition(b.pieces[k]!.midX + r.midX == screen.midX * 2) }
                        s.touchEdge(side)
                        precondition(s == saved)
                        for p in Part.allCases {
                            var test = s
                            test.toggle(p)
                            precondition(test.parts.symmetricDifference(s.parts) == Set([p]))
                            test.toggle(p)
                            precondition(test.parts == s.parts)
                        }
                        s.touchEdge(side)
                        precondition(s == PanelState())
                        s.touchEdge(other)
                        precondition(s.parts.isEmpty && !s.shifted && s.boardHeight == .middle)
                        checked += 1
                    }
                }
                let center = CGPoint(x: screen.midX, y: screen.midY)
                var cursor = PointerState()
                cursor.nudge(CGPoint(x: 10000, y: -10000), seconds: 0.01, bounds: screen, initial: center)
                precondition(cursor.target == CGPoint(x: screen.maxX - 1, y: screen.maxY - 1))
                let dst = CGRect(origin: CGPoint(x: 44, y: -138), size: size)
                let src = CGPoint(x: screen.minX + 75, y: screen.minY + 116)
                let q = Layout.cgPoint(src, appFrame: screen, display: dst)
                precondition(q == CGPoint(x: dst.minX + 75, y: dst.maxY - 116))
            }
        }
    }
    precondition(Layout.ringDiameter * 2 == 25)
    precondition(Layout.travel(delta: CGPoint(x: 1, y: 0), seconds: 0.05).x < 1)
    precondition(Layout.travel(delta: CGPoint(x: 28, y: 0), seconds: 0.02).x > 60)
    print("OK · \(checked) 组位置、边缘、换侧、收起重置及可独立开关的组合。圆环半径已减半。")
    fflush(stdout)
    let codes: [(Stroke, Int64)] = [
        (.back, 51), (.enter, 36), (.left, 123), (.right, 124), (.down, 125), (.up, 126), (.voice, 62),
    ]
    for (value, code) in codes {
        let (a, b) = value.pair()!
        precondition(a.getIntegerValueField(.keyboardEventKeycode) == code)
        precondition(b.getIntegerValueField(.keyboardEventKeycode) == code)
        if value == .voice {
            precondition(a.type == .flagsChanged && b.type == .flagsChanged)
            precondition(a.flags.contains(.maskControl) && a.flags.rawValue & 0x2000 != 0)
            precondition(!b.flags.contains(.maskControl) && b.flags.rawValue & 0x2000 == 0)
        } else {
            precondition(a.type == .keyDown && b.type == .keyUp)
        }
    }
    let letters = Typeboard.rows.flatMap { $0.1 }
    precondition(Set(letters).count == 36 && letters.count == 36 && !letters.contains(62))
    for kind: TapKind in [.single, .secondary, .double] {
        let events = ClickSequence(point: CGPoint(x: 10, y: 20), kind: kind).events()
        let types: [CGEventType] =
            kind == .double
            ? [.leftMouseDown, .leftMouseUp, .leftMouseDown, .leftMouseUp]
            : kind == .secondary ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
        precondition(events.map(\.type) == types)
        precondition(
            events.map { $0.getIntegerValueField(.mouseEventClickState) }
                == (kind == .double ? [1, 1, 2, 2] : [1, 1]))
    }
    print("OK · 36 字母和数字、7 个独立键、右 Control按下及松开、左右键及二连击。均未对外发送。")
    fflush(stdout)
    let testPanel = FloatingPanel(name: "非激活测试")
    precondition(
        !testPanel.canBecomeMain && !testPanel.canBecomeKey && testPanel.styleMask.contains(.nonactivatingPanel)
    )
    var actions = [Op]()
    let call: (Op) -> Void = { actions.append($0) }
    let pointerPlate = PointerPlate(size: Frames.padSize, run: call)
    let pad = pointerPlate.pad
    precondition(pad.single.numberOfTouchesRequired == 1 && pad.single.numberOfClicksRequired == 1)
    precondition(pad.dbl.numberOfTouchesRequired == 1 && pad.dbl.numberOfClicksRequired == 2)
    precondition(pad.gestureRecognizer(pad.single, shouldRequireFailureOf: pad.dbl))
    precondition(pad.gestureRecognizers.compactMap { $0 as? NSClickGestureRecognizer }.count == 2)
    precondition(
        pad.gestureRecognizers.compactMap { $0 as? NSClickGestureRecognizer }.allSatisfy {
            $0.numberOfTouchesRequired == 1
        })
    pad.tapped?()
    precondition(actions.last == .click(.single))
    let buttons = pointerPlate.subviews.compactMap { $0 as? Tile }
    precondition(buttons.map(\.title) == ["左键", "右键"])
    precondition(buttons.map(\.action) == [.click(.single), .click(.secondary)])
    precondition(buttons.allSatisfy { $0.frame.minY > pad.frame.maxY })
    precondition(buttons[0].frame.maxX < buttons[1].frame.minX)
    print("OK · 触控板仅支持单指点击和双击，左键与右键分区，只有右键按钮发出右键。")
    var views: [(String, TouchView)] = [("pad", pointerPlate), ("editor", EditorKeys(run: call))]
    for side in Side.allCases {
        let edge = Edge(side: side, active: false, size: CGSize(width: 26, height: 108), run: call)
        edge.tapped?()
        precondition(actions.last == .edge(side))
        let basic = VoiceHub(side: side, parts: [], run: call)
        precondition(basic.subviews.count == 4)
        let grips = basic.subviews.compactMap { $0 as? Grip }
        precondition(grips.count == 3 && grips.allSatisfy { !$0.active })
        let voice = basic.subviews.compactMap { $0 as? Tile }
        precondition(voice.count == 1 && voice.first!.action == .key(.voice) && voice.first!.title == "语音快捷键")
        let v = voice[0].frame
        for grip in grips {
            if grip.part == .pad { precondition(grip.frame.maxY == v.minY) }
            if grip.part == .editing { precondition(grip.frame.minY == v.maxY) }
            if grip.part == .keyboard {
                precondition(side == .right ? grip.frame.maxX == v.minX : grip.frame.minX == v.maxX)
            }
            grip.tapped?()
            precondition(actions.last == .toggle(grip.part))
        }
        views.append(("hub-" + side.rawValue, basic))
        views.append(
            ("hub-" + side.rawValue + "-active", VoiceHub(side: side, parts: Set(Part.allCases), run: call)))
        views.append(("edge-" + side.rawValue, edge))
    }
    for width: CGFloat in [464, 508, 510, 558, 659, 688, 752, 946] {
        for shifted in [false, true] {
            views.append(
                (
                    "keys-\(Int(width))-\(shifted)",
                    Typeboard(
                        width: width, height: shifted ? .top : .middle,
                        shift: shifted, run: call)
                ))
        }
    }
    for (name, body) in views {
        let tiles = body.subviews.compactMap { $0 as? Tile }
        let controls = body.subviews
        for (i, v) in controls.enumerated() {
            precondition(body.bounds.contains(v.frame) && v.frame.height >= 40 && v.frame.width >= 40)
            precondition(!v.needsPanelToBecomeKey)
            for next in controls.dropFirst(i + 1) {
                let overlap = v.frame.intersection(next.frame)
                precondition(overlap.isNull || overlap.width < 0.001 || overlap.height < 0.001)
            }
        }
        for v in tiles {
            if !v.glyph.isEmpty {
                precondition(NSImage(systemSymbolName: v.glyph, accessibilityDescription: nil) != nil)
            }
            precondition(
                v.gestureRecognizers.contains {
                    $0 is NSClickGestureRecognizer && $0.allowedTouchTypes.contains(.direct)
                })
            precondition(v.tapped != nil)
        }
        if let board = body as? Typeboard {
            precondition(tiles.filter { $0.action == .language }.count == 1)
            precondition(tiles.contains { $0.action == .key(.key(49)) })
            precondition(tiles.allSatisfy { $0.frame.minY >= Frames.dragStrip - 0.01
                && $0.frame.maxY <= body.bounds.height - Frames.dragStrip + 0.01 })
            for corner in BoardCorner.allCases {
                let zone = corner.grip(in: board.bounds)
                precondition(tiles.allSatisfy { !$0.frame.intersects(zone) })
                board.willSlide(from: CGPoint(x: zone.midX, y: zone.midY))
                precondition(board.dragTarget == .resize(corner))
            }
            board.willSlide(from: CGPoint(x: board.bounds.midX, y: 20))
            precondition(board.dragTarget == .keyboard)
            precondition(
                body.gestureRecognizers.contains {
                    $0 is NSPanGestureRecognizer && $0.allowedTouchTypes.contains(.direct)
                })
        }
        if body is EditorKeys {
            precondition(tiles.count == 6)
            for (v, _) in codes where v != .voice { precondition(tiles.contains { $0.action == .key(v) }) }
        }
        testPanel.setContentSize(body.frame.size)
        testPanel.contentView = body
        testPanel.layoutIfNeeded()
        body.displayIfNeeded()
        let bitmap = body.bitmapImageRepForCachingDisplay(in: body.bounds)!
        body.cacheDisplay(in: body.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(
            to: dir.appendingPathComponent(name + ".png"))
        if name == "pad" || name == "editor" || name == "keys-688-false" || name == "hub-right" {
            var through = 0
            var count = 0
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 7) {
                for x in stride(from: 0, to: bitmap.pixelsWide, by: 7) {
                    let alpha = bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 1
                    if alpha > 0.05 {
                        count += 1
                        if alpha < 0.82 { through += 1 }
                    }
                }
            }
            let percent = 100 * through / max(1, count)
            print("透底采样", name, percent, "%")
            fflush(stdout)
            precondition(percent > 65)
        }
        for v in tiles {
            v.tapped?()
            precondition(actions.last == v.action)
        }
    }
    precondition(!testPanel.isKeyWindow && !testPanel.isVisible)
    let board = Typeboard(width: 752, height: .middle, shift: false, run: call)
    testPanel.setContentSize(board.frame.size)
    testPanel.contentView = board
    let original = board.subviews.compactMap { $0 as? Tile }
    let pan = board.gestureRecognizers.first!
    for width: CGFloat in [836, 501, 464, 946, 752] {
        let size = Frames.keyboardSize(width: width)
        testPanel.setContentSize(size)
        testPanel.layoutIfNeeded()
        precondition(board.bounds.size == size && board.gestureRecognizers.first === pan)
        let reference = Typeboard(width: width, height: .middle, shift: false, run: call)
        for (key, expected) in zip(original, reference.subviews) {
            precondition(key.frame == expected.frame)
            let center = CGPoint(x: key.frame.midX, y: key.frame.midY)
            precondition(board.hitTest(board.convert(center, to: board.superview)) === key)
        }
    }
    precondition(actions.count > 0 && !testPanel.isVisible)
    print("OK · 缩放窗口时保留手势和按键，所有触点与新位置一致。")
    print("OK · 可触摸范围、按键防重叠、非激活和透底检查，\(actions.count)个离线操作。")
    fflush(stdout)
    let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 360, height: 96))
    let editor = NSWindow(contentRect: text.frame, styleMask: .titled, backing: .buffered, defer: false)
    editor.isReleasedWhenClosed = false
    editor.contentView = text
    editor.makeFirstResponder(text)
    precondition(!editor.isVisible)
    text.string = "ABC"
    text.setSelectedRange(NSRange(location: 3, length: 0))
    func interpret(_ cmd: Stroke) {
        let down = cmd.pair()!.0
        // A raw event hasn't been delivered by WindowServer. Attach the
        // destination window just as AppKit does when it dispatches one.
        let raw = NSEvent(cgEvent: down)!
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: raw.modifierFlags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: editor.windowNumber, context: nil,
            characters: raw.characters!, charactersIgnoringModifiers: raw.charactersIgnoringModifiers!,
            isARepeat: false, keyCode: raw.keyCode)!
        text.keyDown(with: event)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    interpret(.left)
    precondition(text.selectedRange().location == 2)
    interpret(.back)
    precondition(text.string == "AC")
    interpret(.right)
    precondition(text.selectedRange().location == 2)
    interpret(.enter)
    precondition(text.string == "AC\n")
    interpret(.up)
    precondition(text.selectedRange().location < 3)
    interpret(.down)
    precondition(text.selectedRange().location == 3)
    print("OK · 独立文本视图处理四向键、退格和回车。未操作其他 App。")
}

private func verifyMovement(sizes: [CGSize], shifts: [CGPoint]) {
    var attach = Attachment()
    precondition(attach.observe(nil, available: false, now: 0) == .idle)
    precondition(attach.observe(79, available: true, now: 1) == .attach)
    precondition(attach.observe(79, available: true, now: 2) == .refresh)
    precondition(attach.observe(79, available: false, now: 3) == .hide)
    precondition(attach.observe(79, available: false, now: 6) == .idle)
    precondition(attach.observe(79, available: true, now: 7) == .resume)
    precondition(attach.observe(nil, available: false, now: 8) == .hide)
    precondition(attach.observe(79, available: true, now: 9) == .resume)
    precondition(attach.observe(nil, available: false, now: 10) == .hide)
    precondition(attach.observe(nil, available: false, now: 13) == .detach)
    precondition(attach.display == nil && !attach.showing)
    precondition(attach.observe(90, available: true, now: 21) == .attach)
    precondition(attach.observe(91, available: true, now: 23) == .attach)
    precondition(attach.observe(91, available: true, now: 24) == .refresh)
    print("OK · 未连接登录、连接、暂停、短时丢失、断开清空、再连接及显示器变化的状态转换。")
    var cases = 0
    for size in sizes {
        for origin in shifts {
            let screen = CGRect(origin: origin, size: size)
            let visible = screen.insetBy(dx: 0, dy: 46)
            for side in Side.allCases {
                let other: Side = side == .left ? .right : .left
                var state = PanelState()
                var anchors = EdgeAnchors()
                let f = Frames(screen: screen, visible: visible, state: state)
                let edge = MovingPart.edge(side)
                var d = PanelDrag(edge, frames: f, state: state, anchors: anchors)!
                d.update(CGPoint(x: 2, y: 64), screen: screen, state: &state, anchors: &anchors)
                precondition(d.axis == .vertical && state.side == nil && anchors[other] == 0.5)
                let after = Frames(screen: screen, visible: visible, state: state, anchors: anchors)
                precondition(after.edges[side]!.midY - f.edges[side]!.midY == 64)
                precondition(d.openAfterSwipe(delta: CGPoint(x: 50, y: 5), state: state) == nil)
                d.cancel(state: &state, anchors: &anchors)
                precondition(anchors == EdgeAnchors())
                var swipe = PanelDrag(edge, frames: f, state: state, anchors: anchors)!
                let delta = CGPoint(x: side == .right ? -35 : 35, y: 1)
                swipe.update(delta, screen: screen, state: &state, anchors: &anchors)
                precondition(swipe.openAfterSwipe(delta: delta, state: state) == side)
                precondition(anchors == EdgeAnchors())
                state.touchEdge(side)
                state.toggle(.keyboard)
                let start = Frames(screen: screen, visible: visible, state: state)
                var board = PanelDrag(.keyboard, frames: start, state: state, anchors: anchors)!
                let displacement = CGPoint(x: side == .right ? -18 : 18, y: -40)
                board.update(displacement, screen: screen, state: &state, anchors: &anchors)
                let moved = Frames(screen: screen, visible: visible, state: state)
                let a = start.pieces[.keyboard]!
                let b = moved.pieces[.keyboard]!
                precondition(b.midY == a.midY - 40 && abs(b.midX - a.midX) > 0.1)
                let movedCenter = state.boardCenter!
                state.touchEdge(other)
                precondition(state.boardCenter!.x == 1 - movedCenter.x && state.boardCenter!.y == movedCenter.y)
                state.touchEdge(side)
                board.cancel(state: &state, anchors: &anchors)
                precondition(state.boardCenter == nil && state.parts == [.keyboard])
                for mask in 0...3 {
                    var variant = state
                    if mask & 1 != 0 { variant.toggle(.pad) }
                    if mask & 2 != 0 { variant.toggle(.editing) }
                    for height: CGFloat in [0, 0.1, 0.3, 0.5, 0.8, 1] {
                        anchors[side] = height
                        anchors[other] = 1 - height
                        for x: CGFloat in [0, 0.25, 0.5, 0.75, 1] {
                            for y: CGFloat in [0, 0.25, 0.5, 0.75, 1] {
                                variant.boardCenter = CGPoint(x: x, y: y)
                                let layout = Frames(
                                    screen: screen, visible: visible, state: variant, anchors: anchors)
                                precondition(abs(layout.hub!.midY - layout.edges[side]!.midY) < 1)
                                let rects = layout.interactive
                                for (i, r) in rects.enumerated() {
                                    precondition(visible.contains(r))
                                    for q in rects.dropFirst(i + 1) {
                                        precondition(!r.intersects(q))
                                    }
                                }
                                cases += 1
                            }
                        }
                    }
                    variant.touchEdge(side)
                    precondition(variant == PanelState())
                    variant.touchEdge(other)
                    precondition(variant.boardCenter == nil && variant.parts.isEmpty)
                }
            }
        }
    }
    print("OK · \(cases) 组边缘移动、键盘拖放、移到边界、换侧、防遮挡和拖动取消。")
}

func verifyKeyboardSettings() {
    typealias K = KeyboardLanguage
    let valid: [String: Any] = ["type": "standard", "parameters": [32, 49, 786432]]
    precondition(K.standardNextSource(["enabled": true, "value": valid]))
    precondition(!K.standardNextSource(["enabled": false, "value": valid]))
    precondition(!K.standardNextSource(["enabled": true, "value": ["type": "standard", "parameters": [32, 49, 262144]]]))
    precondition(!K.standardNextSource(nil))
    let chord = K.nextSourceEvents()
    precondition(chord.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [59, 58, 49, 49, 58, 59])
    precondition(chord.map(\.type) == [.flagsChanged, .flagsChanged, .keyDown, .keyUp, .flagsChanged, .flagsChanged])
    let control = CGEventFlags.maskControl
    let both: CGEventFlags = [.maskControl, .maskAlternate]
    precondition(chord.map { $0.flags.intersection(both) } == [control, both, both, both, control, []])
    precondition(chord.last!.flags.isEmpty)
    let abc = K.Source(id: K.abc, language: "en")
    let pinyin = K.Source(id: K.pinyin, language: "zh-Hans")
    let other = K.Source(id: "third-party", language: "zh_Hans_CN")
    let us = K.Source(id: "com.apple.keylayout.US", language: "en")
    let sources = [other, us, pinyin, abc]
    precondition(K.targetID(current: abc.id, sources: sources) == pinyin.id)
    precondition(K.targetID(current: other.id, sources: sources) == pinyin.id)
    precondition(K.targetID(current: pinyin.id, sources: sources) == abc.id)
    precondition(K.targetID(current: us.id, sources: [us, other]) == other.id)
    precondition(K.targetID(current: other.id, sources: [us, other]) == us.id)
    precondition(K.targetID(current: pinyin.id, sources: [pinyin]) == nil)
    let traditional = K.Source(id: "traditional", language: "zh-Hant")
    precondition(K.targetID(current: abc.id, sources: [abc, traditional]) == nil)

    func layout(_ state: PanelState, _ screen: CGRect) -> Frames {
        let visible = screen.insetBy(dx: 0, dy: 40)
        let frames = Frames(screen: screen, visible: visible, state: state)
        let rects = frames.interactive
        for (i, rect) in rects.enumerated() {
            precondition(visible.contains(rect))
            for other in rects.dropFirst(i + 1) { precondition(!rect.intersects(other)) }
        }
        return frames
    }
    let screen = CGRect(x: -1600, y: 120, width: 1600, height: 1000)
    var initial = PanelState()
    initial.touchEdge(.right)
    initial.toggle(.keyboard)
    initial.boardCenter = CGPoint(x: 0.5, y: 0.5)
    let frames = layout(initial, screen)
    let start = frames.pieces[.keyboard]!
    precondition(start.width == Frames.defaultWidth)
    for corner in BoardCorner.allCases {
        var state = initial
        var anchors = EdgeAnchors()
        var drag = PanelDrag(.resize(corner), frames: frames, state: state, anchors: anchors)!
        func resize(_ dx: CGFloat, _ dy: CGFloat) -> CGRect {
            let delta = CGPoint(x: corner.isLeft ? -dx : dx, y: corner.isTop ? dy : -dy)
            drag.update(delta, screen: screen, state: &state, anchors: &anchors)
            return layout(state, screen).pieces[.keyboard]!
        }
        precondition(resize(10000, 10000).width == frames.boardWidths.upperBound)
        precondition(resize(-10000, -10000).width == frames.boardWidths.lowerBound)
        precondition(resize(0, 0) == start)
        precondition(resize(60, 0).width > start.width && resize(0, 60).height > start.height)
        for d: CGFloat in [72, -72] {
            let rect = resize(d, d * Frames.rowRatio)
            precondition(rect.width == start.width + d)
            precondition(corner.isLeft ? rect.maxX == start.maxX : rect.minX == start.minX)
            precondition(corner.isTop ? rect.minY == start.minY : rect.maxY == start.maxY)
        }
        drag.cancel(state: &state, anchors: &anchors)
        precondition(state == initial && anchors == EdgeAnchors())
    }

    let small = CGRect(x: 83, y: -42, width: 1051, height: 686)
    var state = initial
    state.boardWidth = 790
    func width() -> CGFloat { layout(state, small).pieces[.keyboard]!.width }
    state.toggle(.keyboard)
    precondition(!state.parts.contains(.keyboard) && state.boardWidth == 790)
    state.toggle(.keyboard)
    precondition(width() == 790)
    state.touchEdge(.left)
    precondition(width() == 790)
    for tool: Part in [.editing, .pad] {
        state.toggle(tool)
        precondition(width() < 790 && state.boardWidth == 790)
        state.toggle(tool)
        precondition(width() == 790)
    }
    state.touchEdge(.left)
    precondition(state == PanelState(boardWidth: 790))
    state.touchEdge(.right)
    state.toggle(.keyboard)
    precondition(width() == 790)
    state = PanelState()
    state.touchEdge(.right)
    state.toggle(.keyboard)
    precondition(width() == Frames.defaultWidth)
    print("OK · 四角缩放、反向与取消、边界避让、会话内尺寸恢复和中英文输入法选择。")
}
