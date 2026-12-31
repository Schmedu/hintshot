import AppKit
import HintshotCore

/// Full-screen, see-through panel that takes keys without activating Hintshot,
/// so the app underneath stays the active one.
final class OverlayPanel: NSPanel {
    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        animationBehavior = .none   // hints are there at once, and gone at once
        becomesKeyOnlyIfNeeded = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        setFrame(screen.frame, display: false)
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The hints of one screen. The session's coordinates are global points (origin top-left
/// of the main display); `origin` is where this screen's top-left sits in them.
final class OverlayView: NSView {
    let session: HintSession
    let origin: CGPoint
    let screenIndex: Int
    /// Drawn underneath the hints; only for --render, the live overlay sits over the real screen.
    var background: CGImage?
    var onKey: ((NSEvent) -> Void)?
    var onMouseDown: (() -> Void)?

    init(frame: NSRect, session: HintSession, origin: CGPoint, screenIndex: Int) {
        self.session = session
        self.origin = origin
        self.screenIndex = screenIndex
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) { onKey?(event) }
    override func mouseDown(with event: NSEvent) { onMouseDown?() }

    private func pt(_ r: CGRect) -> CGRect { r.offsetBy(dx: -origin.x, dy: -origin.y) }

    // Vimium's look.
    private static let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .bold)
    private static let ink = NSColor(srgbRed: 0.19, green: 0.15, blue: 0.02, alpha: 1)
    private static let typedInk = NSColor(srgbRed: 0.83, green: 0.67, blue: 0.23, alpha: 1)
    private static let fillTop = NSColor(srgbRed: 1.0, green: 0.97, blue: 0.52, alpha: 1)
    private static let fillBottom = NSColor(srgbRed: 1.0, green: 0.77, blue: 0.26, alpha: 1)
    private static let border = NSColor(srgbRed: 0.89, green: 0.75, blue: 0.14, alpha: 1)
    private static let selection = NSColor(srgbRed: 0.2, green: 0.5, blue: 1, alpha: 0.28)

    override func draw(_ dirtyRect: NSRect) {
        if let bg = background, let ctx = NSGraphicsContext.current?.cgContext {
            ctx.saveGState()
            ctx.translateBy(x: 0, y: bounds.height); ctx.scaleBy(x: 1, y: -1)
            ctx.draw(bg, in: bounds)
            ctx.restoreGState()
        }
        guard let d = session.detection else {
            NSColor.black.withAlphaComponent(0.06).setFill()
            bounds.fill()
            drawHelp()
            return
        }
        if session.mode == .copy {
            // Faint boxes show what text was read; the picked start word is blue.
            NSColor.systemBlue.withAlphaComponent(0.35).setStroke()
            for w in d.words where w.screen == screenIndex {
                let p = NSBezierPath(roundedRect: pt(w.rect).insetBy(dx: -1.5, dy: -1), xRadius: 2, yRadius: 2)
                p.lineWidth = 0.5; p.stroke()
            }
            if let s = session.copyStart, d.words[s].screen == screenIndex {
                Self.selection.setFill()
                NSBezierPath(roundedRect: pt(d.words[s].rect).insetBy(dx: -2, dy: -1.5), xRadius: 2, yRadius: 2).fill()
            }
        }
        drawLabels()
        drawHelp()
    }

    private func drawLabels() {
        let here = session.visible.filter { session.targets[$0].screen == screenIndex }
        let labels = here.map { label(session.codes[$0]) }
        var frames = zip(here, labels).map { labelFrame($1.size(), for: session.targets[$0]) }
        // An icon right before its text: move its label aside, or the text's label hides half the code.
        let texts = here.indices.filter { session.targets[here[$0]].isText }
        for n in here.indices where !session.targets[here[n]].isText {
            let icon = session.targets[here[n]].rect
            guard let t = texts.first(where: {
                let text = session.targets[here[$0]].rect
                return text.minX > icon.midX && Detector.sameRow(text, icon) && frames[$0].intersects(frames[n])
            }) else { continue }
            frames[n].origin.x = max(0, frames[t].minX - frames[n].width)
        }
        for (text, frame) in zip(labels, frames) { drawLabel(text, in: frame) }
    }

    private func label(_ code: String) -> NSAttributedString {
        let text = NSMutableAttributedString(string: code.uppercased(),
                                             attributes: [.font: Self.font, .foregroundColor: Self.ink])
        text.addAttribute(.foregroundColor, value: Self.typedInk, range: NSRange(location: 0, length: session.typed.count))
        return text
    }

    private func labelFrame(_ size: CGSize, for t: HintSession.Target) -> CGRect {
        let box = CGSize(width: ceil(size.width) + 6, height: ceil(size.height) + 2)
        let r = pt(t.rect)
        // Text: sit over the word's top-left corner so the word stays readable. Icons: top-left.
        var origin = t.isText
            ? CGPoint(x: r.minX - box.width * 0.5, y: r.minY - box.height * 0.6)
            : CGPoint(x: r.minX - 4, y: r.minY - 4)
        origin.x = min(max(0, origin.x), bounds.width - box.width)
        origin.y = min(max(0, origin.y), bounds.height - box.height)
        return CGRect(origin: origin, size: box)
    }

    private func drawLabel(_ text: NSAttributedString, in rect: CGRect) {
        let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowBlurRadius = 2
        shadow.set()
        Self.fillBottom.setFill(); path.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(starting: Self.fillTop, ending: Self.fillBottom)?.draw(in: path, angle: 90)
        Self.border.setStroke(); path.lineWidth = 1; path.stroke()
        text.draw(at: CGPoint(x: rect.minX + 3, y: rect.minY + 1))
    }

    private func drawHelp() {
        let text = NSAttributedString(string: session.help, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white])
        let size = text.size()
        let box = CGRect(x: (bounds.width - size.width) / 2 - 14, y: bounds.height - size.height - 40,
                         width: size.width + 28, height: size.height + 12)
        NSColor.black.withAlphaComponent(0.78).setFill()
        NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2).fill()
        text.draw(at: CGPoint(x: box.minX + 14, y: box.minY + 6))
    }
}

extension KeyPress {
    init(_ e: NSEvent) {
        self.init()
        switch Int(e.keyCode) {
        case 53: special = .escape
        case 51, 117: special = .backspace
        case 48: special = .tab
        case 36, 76: special = .enter
        default: char = e.charactersIgnoringModifiers?.lowercased().first
        }
        shift = e.modifierFlags.contains(.shift)
        option = e.modifierFlags.contains(.option)
        command = e.modifierFlags.contains(.command)
    }
}
