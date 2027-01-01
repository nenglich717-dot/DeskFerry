import AppKit

/// A gesture holds its original frame so that dragging off screen and then
/// returning is reversible. An inward swipe and a vertical drag are exclusive.
struct PanelDrag {
    enum Axis { case undecided, vertical, inward, free }
    let target: MovingPart
    let start: CGPoint
    let startingAnchors: EdgeAnchors
    let startingBoard: CGPoint?
    let startingWidth: CGFloat?
    let startingSize: CGSize
    let widths: ClosedRange<CGFloat>
    private(set) var axis: Axis = .undecided
    init?(_ target: MovingPart, frames: Frames, state: PanelState, anchors: EdgeAnchors) {
        let frame: CGRect?
        self.target = target
        switch target {
        case .edge(let side): frame = frames.edges[side]
        case .keyboard, .resize:
            frame = frames.pieces[.keyboard]
            axis = .free
        }
        guard let frame else { return nil }
        start = CGPoint(x: frame.midX, y: frame.midY)
        startingAnchors = anchors
        startingBoard = state.boardCenter
        startingWidth = state.boardWidth
        startingSize = frame.size
        widths = frames.boardWidths
    }
    mutating func update(_ delta: CGPoint, screen: CGRect, state: inout PanelState, anchors: inout EdgeAnchors)
    {
        if axis == .undecided, max(abs(delta.y), abs(delta.x)) >= 6 {
            axis = abs(delta.y) >= abs(delta.x) * 0.8 ? .vertical : .inward
        }
        let point = CGPoint(x: start.x + delta.x, y: start.y + delta.y)
        let unit = Layout.fraction(point, of: screen)
        switch (target, axis) {
        case (.edge(let side), .vertical): anchors[side] = unit.y
        case (.keyboard, .free): state.boardCenter = unit
        case (.resize(let corner), .free):
            // Project onto the outward diagonal in screen (y-up) coordinates.
            // Always use the gesture's initial frame, even after hitting a limit.
            let x: CGFloat = corner.isLeft ? -1 : 1
            let y: CGFloat = corner.isTop ? 1 : -1
            let ratio = Frames.rowRatio
            let distance = (x * delta.x + ratio * y * delta.y) / (1 + ratio * ratio)
            let width = Layout.clamp((startingSize.width + distance).rounded(), widths.lowerBound, widths.upperBound)
            let size = Frames.keyboardSize(width: width)
            state.boardWidth = width
            let center = CGPoint(x: start.x + x * (size.width - startingSize.width) / 2,
                                 y: start.y + y * (size.height - startingSize.height) / 2)
            state.boardCenter = Layout.fraction(center, of: screen)
        default: break
        }
    }
    func openAfterSwipe(delta: CGPoint, state: PanelState) -> Side? {
        guard case .edge(let side) = target, axis == .inward, state.side != side,
            Layout.opens(delta, side: side)
        else { return nil }
        return side
    }
    func cancel(state: inout PanelState, anchors: inout EdgeAnchors) {
        anchors = startingAnchors
        state.boardCenter = startingBoard
        state.boardWidth = startingWidth
    }
}

/// Login may precede Sidecar by hours. Keep the app idle with no windows until
/// the paired session appears. A brief sleep does not change the open layout.
struct Attachment {
    enum Change: Equatable { case idle, attach, resume, refresh, hide, detach }
    private(set) var display: CGDirectDisplayID?
    private(set) var showing = false
    private var missingSince: TimeInterval?
    mutating func observe(_ id: CGDirectDisplayID?, available: Bool, now: TimeInterval) -> Change {
        guard let id else {
            guard display != nil else { return .idle }
            if missingSince == nil { missingSince = now }
            if let since = missingSince, now - since >= 2.5 {
                self = Attachment()
                return .detach
            }
            if showing {
                showing = false
                return .hide
            }
            return .idle
        }
        missingSince = nil
        if display != id {
            display = id
            showing = available
            return available ? .attach : .hide
        }
        if available {
            if showing { return .refresh }
            showing = true
            return .resume
        }
        if showing {
            showing = false
            return .hide
        }
        return .idle
    }
}
