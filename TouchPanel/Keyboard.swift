import AppKit

final class Typeboard: Plate {
    static let rows: [(String, [UInt16])] = [
        ("1234567890", [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]),
        ("qwertyuiop", [12, 13, 14, 15, 17, 16, 32, 34, 31, 35]),
        ("asdfghjkl", [0, 1, 2, 3, 5, 4, 38, 40, 37]),
        ("zxcvbnm", [6, 7, 8, 9, 11, 45, 46]),
    ]
    private(set) var dragTarget = MovingPart.keyboard
    private var keys: [(tile: Tile, row: Int, col: CGFloat, span: CGFloat)] = []

    init(width: CGFloat, height: BoardHeight, shift: Bool, run: @escaping (Op) -> Void) {
        super.init(size: Frames.keyboardSize(width: width), draggable: true, run: run)
        func key(
            _ row: Int, _ col: CGFloat, _ span: CGFloat, _ op: Op, _ text: String,
            _ icon: String = "", _ style: Style = .key, spoken: String? = nil
        ) {
            let view = tile(0, 0, 0, 0, op, text, icon, style, spoken: spoken)
            keys.append((view, row, col, span))
        }
        for (row, entry) in Self.rows.enumerated() {
            let letters = row == 0 && shift ? "!@#$%^&*()" : shift ? entry.0.uppercased() : entry.0
            let first = CGFloat(10 - letters.count) / 2
            for (i, pair) in zip(letters, entry.1).enumerated() {
                key(row, first + CGFloat(i), 1, .key(.key(pair.1, shift: shift)), String(pair.0), "", .letter)
            }
        }
        key(3, 0, 1.5, .shift, "", shift ? "shift.fill" : "shift", shift ? .chief : .soft, spoken: "切换大小写")
        key(3, 8.5, 1.5, .key(.back), "", "delete.left", .soft, spoken: "退格")
        key(4, 0, 1, .key(.key(53)), "Esc")
        key(4, 1, 1, .key(.key(43, shift: shift)), shift ? "<" : ",", "", .letter)
        key(4, 2, 1, .key(.key(47, shift: shift)), shift ? ">" : ".", "", .letter)
        key(4, 3, 1, .language, "中/英", "", .soft, spoken: "切换中英文")
        key(4, 4, 2, .key(.key(49)), "空格")
        key(4, 6, 1, .key(.key(44, shift: shift)), shift ? "?" : "/", "", .letter)
        key(4, 7, 1, .moveBoard, "",
            height == .top ? "rectangle.bottomhalf.inset.filled" : "rectangle.tophalf.inset.filled", .soft,
            spoken: height == .top ? "移到下方" : "移到上方")
        key(4, 8, 2, .key(.enter), "回车", "return", .chief)
        layoutKeys()
    }

    // Keep the same recognizer and tiles for the lifetime of the drag.
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        layoutKeys()
    }
    private func layoutKeys() {
        let gap: CGFloat = bounds.width < 560 ? 4 : 6
        let pitch = (bounds.width - 20 + gap) / 10
        let step = (bounds.height - Frames.dragStrip * 2 + 5) / 5
        for key in keys {
            key.tile.frame = CGRect(
                x: 10 + key.col * pitch, y: Frames.dragStrip + CGFloat(key.row) * step,
                width: key.span * pitch - gap, height: step - 5)
            key.tile.needsDisplay = true
        }
        needsDisplay = true
    }
    override func willSlide(from point: CGPoint) {
        let corner = BoardCorner.allCases.first { $0.grip(in: bounds).contains(point) }
        dragTarget = corner.map(MovingPart.resize) ?? .keyboard
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        Skin.handle(CGPoint(x: bounds.midX, y: Frames.dragStrip / 2), vertical: false, length: 54, active: false)
        for corner in BoardCorner.allCases {
            let grip = corner.grip(in: bounds)
            let x = corner.isLeft ? grip.minX + 14 : grip.maxX - 14
            let y = corner.isTop ? grip.minY + 12 : grip.maxY - 12
            let dx: CGFloat = corner.isLeft ? 1 : -1
            let dy: CGFloat = corner.isTop ? 1 : -1
            let line = NSBezierPath()
            line.move(to: CGPoint(x: x, y: y + 15 * dy))
            line.line(to: CGPoint(x: x, y: y + 8 * dy))
            line.curve(to: CGPoint(x: x + 8 * dx, y: y),
                       controlPoint1: CGPoint(x: x, y: y + 3 * dy),
                       controlPoint2: CGPoint(x: x + 3 * dx, y: y))
            line.line(to: CGPoint(x: x + 17 * dx, y: y))
            line.lineCapStyle = .round
            line.lineWidth = 6
            Skin.whiteLine.setStroke()
            line.stroke()
            line.lineWidth = 3.5
            Skin.accent.setStroke()
            line.stroke()
        }
    }
    required init?(coder: NSCoder) { fatalError() }
}
