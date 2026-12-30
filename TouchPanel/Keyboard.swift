import AppKit

final class Typeboard: Plate {
    static let rows: [(String, [UInt16])] = [
        ("1234567890", [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]),
        ("qwertyuiop", [12, 13, 14, 15, 17, 16, 32, 34, 31, 35]),
        ("asdfghjkl", [0, 1, 2, 3, 5, 4, 38, 40, 37]),
        ("zxcvbnm", [6, 7, 8, 9, 11, 45, 46]),
    ]
    init(width: CGFloat, height: BoardHeight, shift: Bool, run: @escaping (Op) -> Void) {
        super.init(size: CGSize(width: width, height: Frames.boardHeight), draggable: true, run: run)
        let base: CGFloat = 10
        let gap: CGFloat = width < 560 ? 4 : 6
        let w = (width - base * 2 + gap) / 10
        let step: CGFloat = 53.5
        let h = step - 5.5
        for (row, entry) in Self.rows.enumerated() {
            let letters = row == 0 && shift ? "!@#$%^&*()" : shift ? entry.0.uppercased() : entry.0
            let x = base + w * CGFloat(10 - letters.count) / 2
            for (i, pair) in zip(letters, entry.1).enumerated() {
                tile(
                    x + w * CGFloat(i), Frames.dragStrip + base + CGFloat(row) * step, w - gap, h,
                    .key(.key(pair.1, shift: shift)), String(pair.0), "", .letter)
            }
        }
        let y = Frames.dragStrip + base + step * 3
        tile(
            base, y, 1.5 * w - gap, h, .shift, "", shift ? "shift.fill" : "shift", shift ? .chief : .soft,
            spoken: "切换大小写")
        tile(base + w * 8.5, y, 1.5 * w - gap, h, .key(.back), "", "delete.left", .soft, spoken: "退格")
        let bottom = y + step
        tile(base, bottom, w - gap, h, .key(.key(53)), "Esc")
        tile(base + w, bottom, w - gap, h, .key(.key(43, shift: shift)), shift ? "<" : ",", "", .letter)
        tile(base + w * 2, bottom, w - gap, h, .key(.key(47, shift: shift)), shift ? ">" : ".", "", .letter)
        tile(base + w * 3, bottom, 3 * w - gap, h, .key(.key(49)), "空格")
        tile(base + w * 6, bottom, w - gap, h, .key(.key(44, shift: shift)), shift ? "?" : "/", "", .letter)
        tile(
            base + w * 7, bottom, w - gap, h, .moveBoard, "",
            height == .top ? "rectangle.bottomhalf.inset.filled" : "rectangle.tophalf.inset.filled", .soft,
            spoken: height == .top ? "移到下方" : "移到上方")
        tile(base + w * 8, bottom, 2 * w - gap, h, .key(.enter), "回车", "return", .chief)
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        Skin.handle(
            CGPoint(x: bounds.midX, y: Frames.dragStrip / 2 + 4), vertical: false, length: 54, active: false)
    }
    required init?(coder: NSCoder) { fatalError() }
}
