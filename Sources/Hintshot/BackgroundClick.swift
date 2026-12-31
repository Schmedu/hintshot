import AppKit

/// A click for one app in the background, for `--demo` in apps that draw everything themselves
/// and offer Accessibility nothing to press (Inkscape and other GTK apps). The app is told that
/// its window is key and gets the mouse events directly; the front app and the real mouse stay
/// as they are (a right-click borrows the pointer, see below). Private macOS calls: only the demo mode uses this.
enum BackgroundClick {
    private typealias GetPSN = @convention(c) (pid_t, UnsafeMutableRawPointer) -> OSStatus
    private typealias PostRecord = @convention(c) (UnsafeRawPointer, UnsafeRawPointer) -> CGError
    private typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void

    static func click(pid: pid_t, window: CGWindowID, bounds: CGRect, at p: CGPoint, right: Bool) throws {
        let services = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY)
        let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
        guard let a = dlsym(services, "GetProcessForPID"), let b = dlsym(skyLight, "SLPSPostEventRecordTo"),
              let c = dlsym(skyLight, "CGEventSetWindowLocation") else {
            throw Capture.Failure(errorDescription: "this macOS has no background clicks")
        }
        let getPSN = unsafeBitCast(a, to: GetPSN.self)
        let postRecord = unsafeBitCast(b, to: PostRecord.self)
        let setWindowLocation = unsafeBitCast(c, to: SetWindowLocation.self)

        // GTK opens a context menu where the real pointer is, not where the click was. So a right-click
        // borrows the pointer for a moment, and only when nobody is using it.
        let home = CGEvent(source: nil)?.location
        if right {
            let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
            guard idle > 2 else { throw Capture.Failure(errorDescription: "someone is at the Mac: no right-click") }
            CGWarpMouseCursorPosition(p)
        }
        defer {
            if right, let home {
                usleep(150_000)
                CGWarpMouseCursorPosition(home)
                CGAssociateMouseAndMouseCursorPosition(1)
            }
        }

        // "Your window is key now": without it the app takes the first click as a wake-up and comes to the front.
        var psn = [UInt32](repeating: 0, count: 2)
        _ = getPSN(pid, &psn)
        var record = [UInt8](repeating: 0, count: 0xf8)
        record[0x04] = 0xf8
        record[0x08] = 0x0d
        record[0x8a] = 0x01
        withUnsafeBytes(of: window) { for i in 0..<4 { record[0x3c + i] = $0[i] } }
        _ = postRecord(psn, record)
        usleep(50_000)

        func post(_ type: CGEventType, clicks: Int64) {
            guard let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p,
                                  mouseButton: right ? .right : .left) else { return }
            e.flags = [] // not the ⇧ someone happens to hold down in another app
            e.setIntegerValueField(.mouseEventClickState, value: clicks)
            for field: UInt32 in [51, 91, 92] { // the window the event belongs to
                CGEventField(rawValue: field).map { e.setIntegerValueField($0, value: Int64(window)) }
            }
            setWindowLocation(e, CGPoint(x: p.x - bounds.minX, y: p.y - bounds.minY))
            e.postToPid(pid)
        }
        post(.mouseMoved, clicks: 0)
        usleep(60_000)
        post(right ? .rightMouseDown : .leftMouseDown, clicks: 1)
        usleep(40_000)
        post(right ? .rightMouseUp : .leftMouseUp, clicks: 1)
    }
}
