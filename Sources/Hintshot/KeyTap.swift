import AppKit

/// Takes the keyboard while the hints are up, without moving focus away from the app
/// underneath: an event tap swallows key presses and hands them to `onKey`.
/// Mouse clicks pass through and only tell us the user clicked.
/// Needs Accessibility (the same permission clicking needs); `start()` is false without it.
final class KeyTap {
    var onKey: ((NSEvent) -> Void)?
    var onMouseDown: (() -> Void)?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// Keys whose key-down we swallowed, so their key-up is swallowed too.
    private var held = Set<Int64>()

    func start() -> Bool {
        let types: [CGEventType] = [.keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, info in
                Unmanaged<KeyTap>.fromOpaque(info!).takeUnretainedValue().handle(type, event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        CFMachPortInvalidate(tap)
        self.tap = nil; source = nil
        onKey = nil; onMouseDown = nil
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        case .keyDown:
            held.insert(event.getIntegerValueField(.keyboardEventKeycode))
            if let ns = NSEvent(cgEvent: event) {
                let onKey = self.onKey
                DispatchQueue.main.async { onKey?(ns) }   // never act inside the tap callback
            }
            return nil
        case .keyUp:
            return held.remove(event.getIntegerValueField(.keyboardEventKeycode)) != nil
                ? nil : Unmanaged.passUnretained(event)
        default:   // a mouse button: let it through, close the hints
            let onMouseDown = self.onMouseDown
            DispatchQueue.main.async { onMouseDown?() }
            return Unmanaged.passUnretained(event)
        }
    }
}
