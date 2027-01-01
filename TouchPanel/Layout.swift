import AppKit

enum Side: String, CaseIterable { case left, right }
enum Part: String, CaseIterable { case pad, editing, keyboard }
enum BoardHeight { case middle, top, bottom }
enum TapKind { case single, secondary, double }
enum MovingPart: Equatable {
    case edge(Side)
    case keyboard
    case resize(BoardCorner)
}

enum BoardCorner: CaseIterable {
    case topLeft, topRight, bottomLeft, bottomRight
    var isLeft: Bool { self == .topLeft || self == .bottomLeft }
    var isTop: Bool { self == .topLeft || self == .topRight }

    // Local view coordinates are flipped. These hit zones sit outside the rows.
    func grip(in bounds: CGRect) -> CGRect {
        let w: CGFloat = 54
        let h = Frames.dragStrip
        return CGRect(x: isLeft ? bounds.minX : bounds.maxX - w,
                      y: isTop ? bounds.minY : bounds.maxY - h, width: w, height: h)
    }
}

/// Fractions of the screen height in AppKit coordinates. Persist just these
/// preferences, never the expanded sections or the contents of any input.
struct EdgeAnchors: Equatable {
    var left: CGFloat = 0.5
    var right: CGFloat = 0.5
    subscript(side: Side) -> CGFloat {
        get { side == .left ? left : right }
        set {
            let fraction = newValue.isFinite ? min(1, max(0, newValue)) : 0.5
            if side == .left { left = fraction } else { right = fraction }
        }
    }
    init() {}
    init(_ store: UserDefaults) {
        for side in Side.allCases {
            if let x = store.object(forKey: "edge.\(side.rawValue).y") as? NSNumber {
                self[side] = CGFloat(x.doubleValue)
            }
        }
    }
    func save(_ side: Side, in store: UserDefaults) {
        store.set(Double(self[side]), forKey: "edge.\(side.rawValue).y")
    }
}

/// There is one open side, never two separately remembered drawers.
struct PanelState: Equatable {
    private(set) var side: Side?
    private(set) var parts = Set<Part>()
    var boardHeight: BoardHeight = .middle
    var boardCenter: CGPoint?
    // The user's preferred width belongs to this attachment, never UserDefaults.
    var boardWidth: CGFloat?
    var shifted = false

    mutating func touchEdge(_ target: Side) {
        if side == target {
            self = PanelState(boardWidth: boardWidth)
        } else {
            if side != nil, let p = boardCenter { boardCenter = CGPoint(x: 1 - p.x, y: p.y) }
            side = target
        }
    }
    mutating func toggle(_ part: Part) {
        guard side != nil else { return }
        if !parts.insert(part).inserted {
            parts.remove(part)
            if part == .keyboard {
                shifted = false
                boardHeight = .middle
                boardCenter = nil
            }
        }
    }
}

struct Frames {
    let screen: CGRect
    let edges: [Side: CGRect]
    let hub: CGRect?
    let pieces: [Part: CGRect]

    static let edgeWidth: CGFloat = 26
    static let voice = CGSize(width: 128, height: 58)
    static let tab: CGFloat = 40
    static let centerSize = CGSize(width: voice.width + tab, height: voice.height + 2 * tab)
    private(set) var boardWidths: ClosedRange<CGFloat> = 0...0
    static let defaultWidth: CGFloat = 752
    static let padFooter: CGFloat = 53
    static let padSize = CGSize(width: 282, height: 136 + padFooter)
    static let editSize = CGSize(width: 246, height: 126)
    static let dragStrip: CGFloat = 40
    static let rowRatio: CGFloat = 266 / 688
    static func keyboardSize(width: CGFloat) -> CGSize {
        // At narrow widths retain five 40 pt rows and four 5 pt gaps.
        CGSize(width: width, height: 2 * dragStrip + max(220, (width * rowRatio).rounded()))
    }

    /// Every visible region has its own window. A click in the gap between two
    /// expanded sections must still reach the underlying Mac desktop.
    init(screen: CGRect, visible: CGRect, state: PanelState, anchors: EdgeAnchors = EdgeAnchors()) {
        self.screen = screen
        let edge = Self.edgeWidth
        let safe = visible.intersection(screen).insetBy(dx: 0, dy: 4)
        let lowerReserve: CGFloat = state.parts.contains(.editing) ? Self.editSize.height + 1 : 0
        // With a short screen, trim the pad before displacing the centered
        // handle. Keep the two mouse buttons full height on either side.
        let centeredSpace = safe.maxY - (screen.minY + round(screen.height / 2)) - Self.centerSize.height / 2 - 1
        let padHeight = min(
            Self.padSize.height, max(Self.padFooter + 96, centeredSpace),
            safe.height - Self.centerSize.height - lowerReserve - 1)
        var handles = [Side: CGRect]()
        for side in Side.allCases {
            let opened = state.side == side
            let half = Self.centerSize.height / 2
            let above: CGFloat =
                opened ? half + (state.parts.contains(.pad) ? padHeight + 1 : 0) : half
            let below: CGFloat =
                opened ? half + (state.parts.contains(.editing) ? Self.editSize.height + 1 : 0) : half
            let desired = screen.minY + round(screen.height * anchors[side])
            let y = Layout.clamp(desired, safe.minY + below, safe.maxY - above)
            let x = side == .left ? screen.minX : screen.maxX - edge
            handles[side] = CGRect(x: x, y: y - 54, width: edge, height: 108)
        }
        edges = handles
        guard let side = state.side else {
            hub = nil
            pieces = [:]
            return
        }
        let centerY = handles[side]!.midY
        let gap: CGFloat = 7
        let outer = side == .right ? screen.maxX - edge : screen.minX + edge
        func rect(_ size: CGSize, _ y: CGFloat, inward: CGFloat = 0) -> CGRect {
            let x = side == .right ? outer - size.width - inward : outer + inward
            return CGRect(x: floor(x), y: floor(y), width: size.width, height: size.height)
        }
        let voiceBox = rect(Self.centerSize, centerY - Self.centerSize.height / 2)
        hub = voiceBox
        var panels = [Part: CGRect]()
        var span = voiceBox.width
        if state.parts.contains(.pad) {
            panels[.pad] = rect(CGSize(width: Self.padSize.width, height: padHeight), voiceBox.maxY + 1)
            span = max(span, Self.padSize.width)
        }
        if state.parts.contains(.editing) {
            panels[.editing] = rect(Self.editSize, voiceBox.minY - 1 - Self.editSize.height)
            span = max(span, Self.editSize.width)
        }
        if state.parts.contains(.keyboard) {
            let room = floor(screen.width - 2 * edge - span - gap - 3)
            let limit = max(1, min(room, floor((safe.height - 2 * Self.dragStrip) / Self.rowRatio)))
            let minimum = min(464, limit)
            boardWidths = minimum...limit
            let preferred = state.boardWidth ?? min(Self.defaultWidth, room - 48)
            let size = Self.keyboardSize(width: Layout.clamp(preferred, minimum, limit))
            let h = size.height
            let y: CGFloat
            switch state.boardHeight {
            case .top: y = visible.maxY - h - 6
            case .bottom: y = visible.minY + 6
            case .middle: y = screen.midY - h / 2
            }
            let home = rect(size, y, inward: span + gap)
            var desired = home
            if let center = state.boardCenter {
                desired.origin = CGPoint(
                    x: screen.minX + center.x * screen.width - size.width / 2,
                    y: screen.minY + center.y * screen.height - h / 2)
            }
            let lane = CGRect(
                x: screen.minX + edge + 3, y: safe.minY, width: screen.width - 2 * (edge + 3),
                height: safe.height)
            panels[.keyboard] = Layout.placeKeyboard(
                desired, in: lane, avoiding: [voiceBox] + Array(panels.values),
                gap: gap, fallback: home)
        }
        pieces = panels
    }

    var interactive: [CGRect] {
        Array(edges.values) + (hub.map { [$0] } ?? []) + Array(pieces.values)
    }
    func clear(_ p: CGPoint) -> Bool {
        screen.contains(p) && !interactive.contains { $0.insetBy(dx: -1, dy: -1).contains(p) }
    }
    // Prefer the current mouse position. If it is over the control just tapped,
    // find an uncovered area so the pointer is visible before the first click.
    func initialAim(_ current: CGPoint) -> CGPoint {
        if clear(current) { return current }
        let middle = CGPoint(x: screen.midX, y: screen.midY)
        if clear(middle) { return middle }
        for y in [0.76, 0.24, 0.89, 0.11] {
            let p = CGPoint(x: screen.midX, y: screen.minY + screen.height * y)
            if clear(p) { return p }
        }
        return middle
    }
}

enum Layout {
    static func clamp(_ x: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
        low > high ? (low + high) / 2 : max(low, min(high, x))
    }
    static func fraction(_ center: CGPoint, of screen: CGRect) -> CGPoint {
        CGPoint(
            x: clamp((center.x - screen.minX) / screen.width, 0, 1),
            y: clamp((center.y - screen.minY) / screen.height, 0, 1))
    }
    // The nearest feasible position is on a screen edge or an obstacle's
    // expanded boundary, or at the requested point. No overlapping hit boxes.
    static func placeKeyboard(
        _ desired: CGRect, in area: CGRect, avoiding blocks: [CGRect],
        gap: CGFloat, fallback: CGRect
    ) -> CGRect {
        let obstacles = blocks.map { $0.insetBy(dx: -gap, dy: -gap) }
        let w = desired.width
        let h = desired.height
        let x0 = clamp(desired.minX.rounded(), area.minX, area.maxX - w)
        let y0 = clamp(desired.minY.rounded(), area.minY, area.maxY - h)
        let xs = [x0, area.minX, area.maxX - w] + obstacles.flatMap { [$0.minX - w, $0.maxX] }
        let ys = [y0, area.minY, area.maxY - h] + obstacles.flatMap { [$0.minY - h, $0.maxY] }
        var best = fallback
        var score = CGFloat.infinity
        for x in xs where x >= area.minX && x + w <= area.maxX {
            for y in ys where y >= area.minY && y + h <= area.maxY {
                let candidate = CGRect(x: x, y: y, width: w, height: h)
                guard
                    !obstacles.contains(where: {
                        $0.intersection(candidate).width > 0 && $0.intersection(candidate).height > 0
                    })
                else { continue }
                let d = (x - x0) * (x - x0) + (y - y0) * (y - y0)
                if d < score {
                    score = d
                    best = candidate
                }
                if d == 0 { return candidate }
            }
        }
        return best
    }
    static let ringDiameter: CGFloat = 12.5  // Old 37 pt bounds inset 6 pt on both sides → 25 pt.
    static let ringBox: CGFloat = 19
    static func point(_ p: CGPoint, inside rect: CGRect) -> CGPoint {
        CGPoint(x: max(rect.minX, min(p.x, rect.maxX - 1)), y: max(rect.minY, min(p.y, rect.maxY - 1)))
    }
    static func cgPoint(_ p: CGPoint, appFrame: CGRect, display: CGRect) -> CGPoint {
        let q = CGPoint(
            x: display.minX + (p.x - appFrame.minX) * display.width / appFrame.width,
            y: display.minY + (appFrame.maxY - p.y) * display.height / appFrame.height)
        return point(q, inside: display)
    }
    static func opens(_ delta: CGPoint, side: Side) -> Bool {
        let inward = side == .right ? -delta.x : delta.x
        return inward >= 13 && inward > abs(delta.y) * 1.15
    }
    static func travel(delta: CGPoint, seconds: Double) -> CGPoint {
        let speed = hypot(delta.x, delta.y) / max(0.008, min(0.12, seconds))
        let gain = 0.48 + 2.72 * min(1, max(0, (speed - 65) / 570))
        return CGPoint(x: delta.x * gain, y: -delta.y * gain)
    }
}
