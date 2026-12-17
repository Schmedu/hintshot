import CoreGraphics
import Foundation
import HintshotCore
import os

let log = Logger(subsystem: "com.schmedu.hintshot", category: "input")

/// Synthetic mouse and key events. Points are global display coordinates (origin top-left of the main display).
/// Everything runs on `queue`, off the main thread, because it waits and sleeps.
enum Input {
    static let queue = DispatchQueue(label: "com.schmedu.hintshot.input")

    static var allowed: Bool { CGPreflightPostEventAccess() }

    /// The ⇧/⌥/⌘ that chose the kind of click is usually still held when the click lands,
    /// and apps read the live modifier state: wait (up to a second) until they're released.
    static func waitForModifiersReleased() {
        let mods: CGEventFlags = [.maskShift, .maskAlternate, .maskCommand, .maskControl]
        let start = Date()
        while !CGEventSource.flagsState(.combinedSessionState).intersection(mods).isEmpty,
              Date().timeIntervalSince(start) < 1 {
            usleep(10_000)
        }
    }

    static func click(at p: CGPoint, _ kind: HintSession.ClickKind) {
        waitForModifiersReleased()
        log.notice("click \(String(describing: kind), privacy: .public) at \(p.x, privacy: .public),\(p.y, privacy: .public)")
        mouse(.mouseMoved, at: p, .left)
        usleep(30_000)   // let the app see the pointer arrive (hover state, tracking areas)
        switch kind {
        case .hover:
            return
        case .left:
            press(at: p, .left, clicks: 1)
        case .right:
            press(at: p, .right, clicks: 1)
        case .double:
            press(at: p, .left, clicks: 1)
            usleep(60_000)
            press(at: p, .left, clicks: 2)
        }
    }

    /// Press at `a`, drag to `b`, release: a real text selection in the app underneath.
    static func drag(from a: CGPoint, to b: CGPoint) {
        waitForModifiersReleased()   // a held ⇧ would extend an old selection instead
        log.notice("drag \(a.x, privacy: .public),\(a.y, privacy: .public) → \(b.x, privacy: .public),\(b.y, privacy: .public)")
        mouse(.mouseMoved, at: a, .left)
        usleep(30_000)
        mouse(.leftMouseDown, at: a, .left)
        let steps = 12
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            usleep(10_000)
            mouse(.leftMouseDragged, at: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), .left)
        }
        usleep(30_000)
        mouse(.leftMouseUp, at: b, .left)
    }

    static func commandC() {
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: 8, keyDown: down) // kVK_ANSI_C
            e?.flags = .maskCommand
            e?.post(tap: .cghidEventTap)
            usleep(20_000)
        }
    }

    /// Down, a human-length pause, up: some controls ignore a press and release in the same instant.
    private static func press(at p: CGPoint, _ button: CGMouseButton, clicks: Int64) {
        let (down, up): (CGEventType, CGEventType) = button == .right
            ? (.rightMouseDown, .rightMouseUp) : (.leftMouseDown, .leftMouseUp)
        mouse(down, at: p, button, clicks: clicks)
        usleep(40_000)
        mouse(up, at: p, button, clicks: clicks)
    }

    private static func mouse(_ type: CGEventType, at p: CGPoint, _ button: CGMouseButton, clicks: Int64 = 1) {
        let e = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState),
                        mouseType: type, mouseCursorPosition: p, mouseButton: button)
        e?.flags = []
        e?.setIntegerValueField(.mouseEventClickState, value: clicks)
        e?.post(tap: .cghidEventTap)
    }
}
