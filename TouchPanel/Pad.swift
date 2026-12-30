import AppKit

/// Both buttons have their own hit targets. The pad itself can only left-click.
final class PointerPlate: Plate {
    let pad: PadView
    init(size: CGSize, run: @escaping (Op) -> Void) {
        let height = size.height - Frames.padFooter
        pad = PadView(size: CGSize(width: size.width, height: height), run: run)
        super.init(size: size, run: run)
        addSubview(pad)
        let width = (size.width - 6) / 2
        tile(0, height + 5, width, Frames.padFooter - 5, .click(.single), "左键")
        tile(width + 6, height + 5, width, Frames.padFooter - 5, .click(.secondary), "右键", "", .soft)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {}
}

final class PadView: TouchView, NSGestureRecognizerDelegate {
    let single = NSClickGestureRecognizer()
    let dbl = NSClickGestureRecognizer()
    private let run: (Op) -> Void
    var tracking = false { didSet { needsDisplay = true } }
    var touched = false { didSet { needsDisplay = true } }
    init(size: CGSize, run: @escaping (Op) -> Void) {
        self.run = run
        super.init(CGRect(origin: .zero, size: size))
        for g in [single, dbl] {
            g.target = self
            g.action = #selector(recognize(_:))
            g.allowedTouchTypes = .direct
            g.numberOfTouchesRequired = 1
            g.numberOfClicksRequired = g === dbl ? 2 : 1
            g.buttonMask = 1
            g.delegate = self
            addGestureRecognizer(g)
        }
        installDrag()
        buttonLabel("触控板")
        setAccessibilityHelp("单指滑动移动圆点，轻点为左键，连点两下双击。右键请点下方按钮。")
        tapped = { run(.click(.single)) }
    }
    required init?(coder: NSCoder) { fatalError() }
    func gestureRecognizer(_ g: NSGestureRecognizer, shouldRequireFailureOf other: NSGestureRecognizer) -> Bool
    {
        g === single && other === dbl
    }
    @objc private func recognize(_ g: NSClickGestureRecognizer) {
        guard g.state == .ended, !tracking else { return }
        touched = true
        run(.click(g === dbl ? .double : .single))
    }
    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 1.2, dy: 1.2)
        Skin.shape(
            r, 18, Skin.color(0xC0DBFF, alpha: tracking ? 0.38 : 0.26),
            tracking ? Skin.accent : Skin.outline, line: tracking ? 1.7 : 1)
        Skin.shape(r.insetBy(dx: 1, dy: 1), 17, .clear, Skin.whiteLine, line: 0.75)
        Skin.color(0x496C98, alpha: 0.23).setFill()
        for y in 0...8 {
            for x in 0...20 where y == 0 || y == 8 || x == 0 || x == 20 {
                let cx = bounds.midX + CGFloat(x - 10) * 12.5
                let cy = bounds.midY + CGFloat(y - 4) * (bounds.height - 32) / 8
                NSBezierPath(ovalIn: CGRect(x: cx - 0.9, y: cy - 0.9, width: 1.8, height: 1.8)).fill()
            }
        }
        if !touched {
            Skin.shadow(false) {
                Skin.symbol(
                    "cursorarrow.motionlines", in: bounds, size: 23, color: Skin.color(0x1B519D, alpha: 0.70))
            }
        }
    }
}

final class Note: TouchView {
    let line: String
    init(_ text: String) {
        line = text
        let width =
            ceil(
                (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 14, weight: .medium)])
                    .width) + 34
        super.init(CGRect(x: 0, y: 0, width: width, height: 38))
        setAccessibilityElement(true)
        setAccessibilityLabel(text)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        Skin.shape(bounds.insetBy(dx: 1, dy: 1), 16, Skin.color(0x142845, alpha: 0.72), Skin.whiteLine)
        Skin.label(line, bounds, 14, .white)
    }
}
