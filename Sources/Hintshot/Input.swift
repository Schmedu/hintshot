import CoreGraphics
import Foundation
import HintshotCore

/// Synthetic mouse and key events. Points are global display coordinates (origin top-left of the main display).
enum Input {
    static var allowed: Bool { CGPreflightPostEventAccess() }

    static func click(at p: CGPoint, _ kind: HintSession.ClickKind) {
        mouse(.mouseMoved, at: p, .left)
        switch kind {
        case .hover:
            return
        case .left:
            usleep(15_000)
            mouse(.leftMouseDown, at: p, .left); mouse(.leftMouseUp, at: p, .left)
        case .right:
            usleep(15_000)
            mouse(.rightMouseDown, at: p, .right); mouse(.rightMouseUp, at: p, .right)
        case .double:
            usleep(15_000)
            mouse(.leftMouseDown, at: p, .left, clicks: 1); mouse(.leftMouseUp, at: p, .left, clicks: 1)
            mouse(.leftMouseDown, at: p, .left, clicks: 2); mouse(.leftMouseUp, at: p, .left, clicks: 2)
        }
    }

    /// Press at `a`, drag to `b`, release: a real text selection in the app underneath.
    static func drag(from a: CGPoint, to b: CGPoint) {
        mouse(.mouseMoved, at: a, .left)
        usleep(20_000)
        mouse(.leftMouseDown, at: a, .left)
        let steps = 12
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            usleep(8_000)
            mouse(.leftMouseDragged, at: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), .left)
        }
        usleep(20_000)
        mouse(.leftMouseUp, at: b, .left)
    }

    static func commandC() {
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: 8, keyDown: down) // kVK_ANSI_C
            e?.flags = .maskCommand
            e?.post(tap: .cghidEventTap)
        }
    }

    private static func mouse(_ type: CGEventType, at p: CGPoint, _ button: CGMouseButton, clicks: Int64 = 1) {
        let e = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState),
                        mouseType: type, mouseCursorPosition: p, mouseButton: button)
        e?.flags = []   // the ⇧/⌥/⌘ that chose the click kind must not reach the app
        e?.setIntegerValueField(.mouseEventClickState, value: clicks)
        e?.post(tap: .cghidEventTap)
    }
}
