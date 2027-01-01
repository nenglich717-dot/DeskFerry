import AppKit

enum Op: Equatable {
    case edge(Side)
    case toggle(Part)
    case stop, shift, language, moveBoard
    case key(Stroke)
    case click(TapKind)
}

enum Skin {
    static func color(_ rgb: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: alpha)
    }
    static let ink = color(0x102139)
    static let accent = color(0x075ACE)
    static let voice = color(0x034EC5, alpha: 0.66)
    static let outline = color(0x526F99, alpha: 0.42)
    static let whiteLine = color(0xFFFFFF, alpha: 0.85)
    static let surface = color(0xD9E9FF, alpha: 0.19)
    static let soft = color(0xBCD9FF, alpha: 0.47)
    static let key = color(0xFFFFFF, alpha: 0.38)

    static func shape(
        _ frame: NSRect, _ radius: CGFloat, _ fill: NSColor, _ border: NSColor? = nil,
        line: CGFloat = 0.9
    ) {
        let path = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
        fill.setFill()
        path.fill()
        if let border {
            border.setStroke()
            path.lineWidth = line
            path.stroke()
        }
    }
    static func shadow(_ bright: Bool, _ draw: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        let shade = NSShadow()
        shade.shadowColor = bright ? color(0x09274E, alpha: 0.66) : NSColor.white.withAlphaComponent(0.98)
        shade.shadowBlurRadius = bright ? 2.2 : 2.5
        shade.shadowOffset = .zero
        shade.set()
        draw()
        NSGraphicsContext.restoreGraphicsState()
    }
    static func label(
        _ value: String, _ rect: NSRect, _ size: CGFloat, _ color: NSColor = ink,
        _ weight: NSFont.Weight = .medium
    ) {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byClipping
        let attr: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: color, .paragraphStyle: style,
        ]
        let s = value as NSString
        let h = ceil(s.size(withAttributes: attr).height)
        s.draw(
            in: NSRect(x: rect.minX, y: floor(rect.midY - h / 2), width: rect.width, height: h + 1),
            withAttributes: attr)
    }
    static func symbol(
        _ name: String, in rect: NSRect, size: CGFloat, color: NSColor = ink,
        weight: NSFont.Weight = .medium
    ) {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil),
            let img = base.withSymbolConfiguration(
                .init(pointSize: size, weight: weight)
                    .applying(.init(paletteColors: [color])))
        else { return }
        let box = NSRect(
            x: rect.midX - img.size.width / 2, y: rect.midY - img.size.height / 2,
            width: img.size.width, height: img.size.height)
        img.draw(in: box, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    // These are real per-pixel alpha fills. A blur material obscures small type on the desktop.
    static func base(_ bounds: NSRect) {
        let r = bounds.insetBy(dx: 1.0, dy: 1.0)
        shape(r, 18, surface, outline)
        shape(r.insetBy(dx: 1, dy: 1), 17, .clear, whiteLine, line: 0.7)
    }
    static func handle(_ p: CGPoint, vertical: Bool, length: CGFloat, active: Bool) {
        let size = CGSize(width: vertical ? 5 : length, height: vertical ? length : 5)
        let rect = CGRect(
            x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width, height: size.height)
        let tone = active ? color(0x006BFA, alpha: 0.88) : color(0x435778, alpha: 0.60)
        shape(
            rect.insetBy(dx: -1, dy: -1), 4, NSColor.white.withAlphaComponent(0.74),
            color(0x1A365B, alpha: 0.15), line: 0.6)
        shape(rect, 3, tone)
    }
}

final class FloatingPanel: NSPanel {
    override var canBecomeMain: Bool { false }
    override var canBecomeKey: Bool { false }
    init(name: String, z: Int = 0) {
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = name
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        isMovable = false
        hidesOnDeactivate = false
        worksWhenModal = true
        isRestorable = false
        animationBehavior = .none
        level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + z)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }
}

class TouchView: NSView {
    typealias Sliding = (NSGestureRecognizer.State, CGPoint) -> Void
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var needsPanelToBecomeKey: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var tapped: (() -> Void)?
    var panned: Sliding?
    var sliding: Sliding?
    private var dragOrigin: CGPoint?
    private var dragOffset = CGPoint.zero
    var blockedUntil: TimeInterval = 0
    init(_ frame: NSRect, tap: Bool = false, pan: Bool = false) {
        super.init(frame: frame)
        allowedTouchTypes = .direct
        if pan { installDrag() }
        if tap {
            let click = NSClickGestureRecognizer(target: self, action: #selector(onTap(_:)))
            click.allowedTouchTypes = .direct
            click.numberOfClicksRequired = 1
            click.numberOfTouchesRequired = 1
            addGestureRecognizer(click)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    func installDrag() {
        let drag = NSPanGestureRecognizer(target: self, action: #selector(onPan(_:)))
        drag.allowedTouchTypes = .direct
        drag.minimumNumberOfTouches = 1
        drag.maximumNumberOfTouches = 1
        addGestureRecognizer(drag)
    }
    @objc private func onTap(_ g: NSClickGestureRecognizer) {
        guard g.state == .ended else { return }
        let now = ProcessInfo.processInfo.systemUptime
        var ancestor: NSView? = self
        while let v = ancestor {
            if let touch = v as? TouchView, touch.dragOrigin != nil || now <= touch.blockedUntil { return }
            ancestor = v.superview
        }
        tapped?()
    }
    func willSlide(from point: CGPoint) {}
    @objc private func onPan(_ g: NSPanGestureRecognizer) {
        blockedUntil = ProcessInfo.processInfo.systemUptime + 0.08
        let translation = g.translation(in: self)
        guard let sliding, let window else {
            panned?(g.state, translation)
            return
        }
        // A moving view has a moving coordinate origin. Follow the physical
        // finger in desktop coordinates instead of adding window motion twice.
        let absolute = window.convertPoint(toScreen: g.location(in: nil))
        if g.state == .began {
            let local = g.location(in: self)
            willSlide(from: CGPoint(x: local.x - translation.x, y: local.y - translation.y))
            dragOrigin = CGPoint(x: absolute.x - translation.x, y: absolute.y + translation.y)
            dragOffset = .zero
        }
        guard let start = dragOrigin else { return }
        if g.state == .began || g.state == .changed {
            dragOffset = CGPoint(x: absolute.x - start.x, y: absolute.y - start.y)
        } else {
            dragOrigin = nil
        }
        sliding(g.state, dragOffset)
    }
    func buttonLabel(_ text: String) {
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(text)
    }
    @discardableResult override func accessibilityPerformPress() -> Bool {
        guard let tapped else { return false }
        tapped()
        return true
    }
}

final class Edge: TouchView {
    let side: Side
    private var active: Bool
    private let run: (Op) -> Void
    init(side: Side, active: Bool, size: CGSize, run: @escaping (Op) -> Void) {
        self.side = side
        self.active = active
        self.run = run
        super.init(CGRect(origin: .zero, size: size), tap: true, pan: true)
        reflect(active)
        tapped = { run(.edge(side)) }
        setAccessibilityHelp("轻点开合，沿边缘上下拖动调整高度")
        let press = NSPressGestureRecognizer(target: self, action: #selector(longPress(_:)))
        press.allowedTouchTypes = .direct
        press.minimumPressDuration = 1.0
        press.allowableMovement = 6
        addGestureRecognizer(press)
    }
    func reflect(_ open: Bool) {
        active = open
        let prefix = side == .left ? "左侧" : "右侧"
        buttonLabel(prefix + (open ? "收起" : "展开"))
        needsDisplay = true
    }
    @objc private func longPress(_ gesture: NSPressGestureRecognizer) {
        guard gesture.state == .began, ProcessInfo.processInfo.systemUptime > blockedUntil else { return }
        blockedUntil = ProcessInfo.processInfo.systemUptime + 0.8
        let menu = NSMenu()
        let stop = menu.addItem(withTitle: "退出随航触控", action: #selector(stopPanel), keyEquivalent: "")
        stop.target = self
        menu.popUp(positioning: nil, at: CGPoint(x: bounds.midX, y: bounds.midY), in: self)
    }
    @objc private func stopPanel() { run(.stop) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        Skin.color(0x2D4A69, alpha: 0.012).setFill()
        bounds.fill()
        let x = side == .right ? bounds.maxX - 9 : CGFloat(9)
        Skin.handle(CGPoint(x: x, y: bounds.midY), vertical: true, length: 54, active: active)
    }
}

final class Grip: TouchView {
    let part: Part
    let active: Bool
    init(_ rect: CGRect, part: Part, active: Bool, run: @escaping (Op) -> Void) {
        self.part = part
        self.active = active
        super.init(rect, tap: true)
        let name = part == .pad ? "触控板" : part == .editing ? "编辑键" : "键盘"
        buttonLabel((active ? "收起" : "展开") + name)
        tapped = { run(.toggle(part)) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        Skin.color(0x375475, alpha: 0.012).setFill()
        bounds.fill()
        let vertical = part == .keyboard
        Skin.handle(
            CGPoint(x: bounds.midX, y: bounds.midY), vertical: vertical,
            length: vertical ? 32 : 44, active: active)
    }
}

final class AimView: NSView {
    var flash = false { didSet { needsDisplay = true } }
    override var isOpaque: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let inset = (bounds.width - Layout.ringDiameter) / 2
        let outer = NSBezierPath(ovalIn: bounds.insetBy(dx: inset, dy: inset))
        NSColor.white.setStroke()
        outer.lineWidth = 2
        outer.stroke()
        (flash ? NSColor.systemGreen : Skin.accent).setStroke()
        outer.lineWidth = 1
        outer.stroke()
        let r: CGFloat = 1.0
        let dot = NSBezierPath(
            ovalIn: NSRect(x: bounds.midX - r, y: bounds.midY - r, width: r * 2, height: r * 2))
        NSColor.white.setStroke()
        dot.lineWidth = 0.8
        dot.stroke()
        Skin.accent.setFill()
        dot.fill()
    }
}

enum Style { case key, voice, soft, chief, letter }
final class Tile: TouchView {
    let action: Op
    let title: String
    let glyph: String
    let style: Style
    private var hot = false
    init(
        _ frame: CGRect, _ op: Op, _ text: String, _ icon: String, _ style: Style,
        _ spoken: String?, run: @escaping (Op) -> Void
    ) {
        self.action = op
        self.title = text
        self.glyph = icon
        self.style = style
        super.init(frame, tap: true)
        buttonLabel(spoken ?? text)
        tapped = { [weak self] in
            guard let self else { return }
            self.hot = true
            self.needsDisplay = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.13) { [weak self] in
                self?.hot = false
                self?.needsDisplay = true
            }
            run(op)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let voice = style == .voice
        let bright = voice || style == .chief
        let r = bounds.insetBy(dx: 1, dy: 1)
        let corner: CGFloat = voice ? 20 : style == .letter ? 10 : 13
        let bg: NSColor
        switch style {
        case .voice: bg = Skin.voice
        case .chief: bg = Skin.color(0x0757CC, alpha: 0.61)
        case .soft: bg = Skin.soft
        case .key, .letter: bg = Skin.key
        }
        let tint = hot ? (bright ? Skin.color(0x073F9F, alpha: 0.83) : Skin.color(0x93C2FF, alpha: 0.65)) : bg
        Skin.shape(r, corner, tint, bright ? Skin.whiteLine : Skin.outline)
        Skin.shape(
            r.insetBy(dx: 1, dy: 1), corner - 1, .clear, NSColor.white.withAlphaComponent(bright ? 0.26 : 0.64),
            line: 0.65)
        let ink = bright ? NSColor.white : style == .soft ? Skin.color(0x073F9F) : Skin.ink
        Skin.shadow(bright) {
            if glyph.isEmpty {
                let scale = superview is Typeboard ? min(1.4, max(0.9, bounds.height / 48)) : 1
                let size = action == .language ? min(16 * scale, (bounds.width - 5) / 2.5)
                    : (style == .letter ? 20 : 15) * scale
                Skin.label(title, bounds, size, ink, .medium)
            } else if title.isEmpty {
                Skin.symbol(glyph, in: bounds, size: style == .letter ? 17 : 19, color: ink, weight: .semibold)
            } else {
                let fs: CGFloat = voice ? 16 : 15
                let tw = ceil(
                    (title as NSString).size(withAttributes: [
                        .font: NSFont.systemFont(ofSize: fs, weight: .semibold)
                    ]).width)
                let start = (bounds.width - tw - 26) / 2
                Skin.symbol(
                    glyph, in: CGRect(x: start, y: 0, width: 20, height: bounds.height),
                    size: voice ? 17 : 15, color: ink, weight: .semibold)
                Skin.label(
                    title, CGRect(x: start + 26, y: 0, width: tw + 1, height: bounds.height), fs, ink, .semibold
                )
            }
        }
    }
}

class Plate: TouchView {
    let run: (Op) -> Void
    init(size: CGSize, draggable: Bool = false, run: @escaping (Op) -> Void) {
        self.run = run
        super.init(CGRect(origin: .zero, size: size), pan: draggable)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    @discardableResult func tile(
        _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
        _ op: Op, _ title: String, _ glyph: String = "", _ style: Style = .key,
        spoken: String? = nil
    ) -> Tile {
        let v = Tile(CGRect(x: x, y: y, width: w, height: h), op, title, glyph, style, spoken, run: run)
        addSubview(v)
        return v
    }
    override func draw(_ dirtyRect: NSRect) { Skin.base(bounds) }
}

final class VoiceHub: Plate {
    init(side: Side, parts: Set<Part>, run: @escaping (Op) -> Void) {
        super.init(size: Frames.centerSize, run: run)
        let v = Frames.voice
        let tab = Frames.tab
        let x: CGFloat = side == .right ? tab : 0
        tile(x, tab, v.width, v.height, .key(.voice), "语音快捷键", "mic.fill", .voice)
        func grip(_ p: Part, _ rect: CGRect) {
            addSubview(Grip(rect, part: p, active: parts.contains(p), run: run))
        }
        grip(.pad, CGRect(x: x, y: 0, width: v.width, height: tab))
        grip(.editing, CGRect(x: x, y: tab + v.height, width: v.width, height: tab))
        grip(.keyboard, CGRect(x: side == .right ? 0 : v.width, y: tab, width: tab, height: v.height))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {}  // clear around the four controls
}

final class EditorKeys: Plate {
    init(run: @escaping (Op) -> Void) {
        super.init(size: Frames.editSize, run: run)
        let col = (Frames.editSize.width - 12) / 3
        for (i, key) in [Stroke.back, .up, .enter, .left, .down, .right].enumerated() {
            let names = ["退格", "上", "回车", "左", "下", "右"]
            let symbols = ["delete.left", "arrow.up", "return", "arrow.left", "arrow.down", "arrow.right"]
            tile(
                9 + CGFloat(i % 3) * col, 9 + CGFloat(i / 3) * 57, col - 6, 51, .key(key), "", symbols[i],
                key == .enter ? .soft : .key, spoken: names[i])
        }
    }
    required init?(coder: NSCoder) { fatalError() }
}
