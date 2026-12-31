import AppKit
import ApplicationServices
import HintshotCore

/// `Hintshot --demo <displayID> <step> <step> …` plays a scripted run on one screen, for
/// recording a demo while someone works on the others: the same capture, detection, codes and
/// overlay as the app, but nothing takes the keyboard, and the target is pressed through
/// Accessibility instead of with the real mouse, or with a click sent to that app alone where
/// Accessibility sees nothing (`BackgroundClick`).
///
/// Steps: `wait:<seconds>`, `keys:<seconds>` (pause between the letters of a code), `hints` (open them), `pick:<text>` (type the code of the target that
/// reads like this, an exact match first), `pick:<text>@<n>` (the n-th such target), `right:<text>` (the same
/// with ⇧: right-click), `dismiss` (close the menu a right-click opened), `copy` (V: copy mode; the next two
/// picks are the first and the last word), `list` (print the targets), `close`.
/// `icon:<x>,<y>` picks the icon nearest to that spot, in points from the screen's top-left corner;
/// `righticon:<x>,<y>` right-clicks it.
/// Copied text is only shown and printed: the clipboard belongs to whoever is working.
final class DemoRun: NSObject, NSApplicationDelegate {
    private let display: CGDirectDisplayID
    private let steps: [String]
    private var panel: OverlayPanel?
    private var view: OverlayView?
    private var session: HintSession?
    private var reader: ScreenReader?
    private let toast = Toast()
    /// The app whose menu a right-click opened.
    private var menuOwner: pid_t?
    /// Pause between the letters of a code. Whoever watches has to find the letters first,
    /// so recordings need more than a typist would (`keys:0.8`).
    private var keyPause: Duration = .milliseconds(280)

    init(display: CGDirectDisplayID, steps: [String]) {
        self.display = display
        self.steps = steps
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do {
                for step in steps { try await run(step) }
                exit(0)
            } catch {
                print("demo: \(error.localizedDescription)")
                exit(1)
            }
        }
    }

    @MainActor private func run(_ step: String) async throws {
        let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
        let arg = parts.count > 1 ? parts[1] : ""
        switch parts[0] {
        case "wait": try await Task.sleep(for: .seconds(Double(arg) ?? 1))
        case "keys": keyPause = .seconds(Double(arg) ?? 0.28)
        case "hints": try await open()
        case "pick": try await pick(arg)
        case "right": try await pick(arg, rightClick: true)
        case "icon": try await pickIcon(arg)
        case "righticon": try await pickIcon(arg, rightClick: true)
        case "dismiss": dismissMenu()
        case "copy":
            _ = session?.press(KeyPress(char: "v"))
            view?.needsDisplay = true
        case "close": close()
        case "list":
            for i in session?.targets.indices ?? 0..<0 { print(session!.codes[i], label(i), session!.targets[i].rect) }
        default: throw Capture.Failure(errorDescription: "unknown step \(step)")
        }
    }

    @MainActor private func open() async throws {
        guard let screen = NSScreen.screens.first(where: { $0.displayID == display }) else {
            throw Capture.Failure(errorDescription: "display \(display) not found")
        }
        let bounds = CGDisplayBounds(display)
        let scale = screen.backingScaleFactor
        let image = try await Capture.displays([(display, scale)])[0]
        let session = HintSession(mode: .click)
        let reader = ScreenReader()
        self.reader = reader
        let panel = OverlayPanel(screen: screen)
        let view = OverlayView(frame: NSRect(origin: .zero, size: screen.frame.size), session: session,
                               origin: bounds.origin, screenIndex: 0)
        panel.contentView = view
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()
        (self.panel, self.view, self.session) = (panel, view, session)

        // Like the app: labels after the quick pass, the full pass adds to them.
        let started = Date()
        let pointsPerPixel = bounds.width / CGFloat(image.width)
        reader.read([(image, scale)], first: 0) { _, pass, d in
            let d = d.placed(at: bounds.origin, pointsPerPixel: pointsPerPixel, screen: 0)
            DispatchQueue.main.async {
                guard self.session === session else { return }
                session.add(d, screen: 0, pass: pass)
                view.needsDisplay = true
                print(String(format: "%@ pass in %.2fs, %d targets", pass == .quick ? "quick" : "full",
                             Date().timeIntervalSince(started), session.targets.count))
            }
        }
        while session.targets.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func close() {
        reader?.cancel()
        panel?.orderOut(nil)
        (panel, view, session, reader) = (nil, nil, nil, nil)
    }

    private func label(_ i: Int) -> String {
        guard let session, let d = session.detection else { return "" }
        switch session.targets[i].kind {
        case .word(let w): return d.words[w].text
        case .segment(let s): return d.segments[s].words.map { d.words[$0].text }.joined(separator: " ")
        case .icon: return "(icon)"
        }
    }

    @MainActor private func pick(_ arg: String, rightClick: Bool = false) async throws {
        guard let session else { throw Capture.Failure(errorDescription: "pick without hints") }
        // The quick pass misreads letters, so the name is looked up in what the full pass read;
        // the code is the one that has been on screen since the quick pass.
        while session.isReading { try await Task.sleep(for: .milliseconds(20)) }
        guard let d = session.detection else { return }
        let bits = arg.split(separator: "@").map(String.init)
        let named = session.mode == .copy
            ? d.words.map { (text: $0.text.trimmingCharacters(in: .punctuationCharacters), rect: $0.rect) }
            : d.segments.map { (text: $0.words.map { d.words[$0].text }.joined(separator: " "), rect: $0.rect) }
        let exact = named.filter { $0.text.caseInsensitiveCompare(bits[0]) == .orderedSame }
        let matches = exact.isEmpty ? named.filter { $0.text.localizedCaseInsensitiveContains(bits[0]) } : exact
        let n = bits.count > 1 ? (Int(bits[1]) ?? 1) - 1 : 0
        guard matches.indices.contains(n) else {
            throw Capture.Failure(errorDescription: "no target reads “\(bits[0])”")
        }
        let spot = matches[n].rect.insetBy(dx: -3, dy: -3)
        guard let i = session.targets.indices.first(where: {
            session.targets[$0].isText && spot.contains(CGPoint(x: session.targets[$0].rect.midX, y: session.targets[$0].rect.midY))
        }) else { throw Capture.Failure(errorDescription: "“\(matches[n].text)” has no hint") }
        print("“\(matches[n].text)” is \(session.codes[i].uppercased())")
        try await type(session.codes[i], in: session, rightClick: rightClick)
    }

    @MainActor private func pickIcon(_ arg: String, rightClick: Bool = false) async throws {
        guard let session else { throw Capture.Failure(errorDescription: "icon without hints") }
        while session.isReading { try await Task.sleep(for: .milliseconds(20)) }
        let xy = arg.split(separator: ",").compactMap { Double($0) }
        guard xy.count == 2 else { throw Capture.Failure(errorDescription: "icon needs x,y") }
        let origin = CGDisplayBounds(display).origin
        func distance(_ i: Int) -> CGFloat {
            hypot(session.targets[i].rect.midX - origin.x - xy[0], session.targets[i].rect.midY - origin.y - xy[1])
        }
        guard let i = session.targets.indices.filter({ !session.targets[$0].isText }).min(by: { distance($0) < distance($1) }) else {
            throw Capture.Failure(errorDescription: "no icons")
        }
        print("icon is \(session.codes[i].uppercased()), \(Int(distance(i))) pt away")
        try await type(session.codes[i], in: session, rightClick: rightClick)
    }

    /// Types a code letter by letter and does what it stands for.
    @MainActor private func type(_ code: String, in session: HintSession, rightClick: Bool = false) async throws {
        for (i, c) in code.enumerated() {
            if i > 0 { try await Task.sleep(for: keyPause) }
            switch session.press(KeyPress(char: c, shift: rightClick && i == code.count - 1)) {
            case .act(.click(let point, let kind)):
                close()
                try await Task.sleep(for: .milliseconds(50))
                if kind == .right { try showMenu(at: point) } else { try press(at: point) }
                return
            case .act(.copy(let text)):
                close()
                print("copied “\(text)”")
                toast.show("Copied “\(text.replacingOccurrences(of: "\n", with: " ⏎ "))”",
                           on: NSScreen.screens.first { $0.displayID == display }, seconds: 3.5)
                return
            default: view?.needsDisplay = true
            }
        }
    }

    // MARK: Pressing without the mouse

    /// The frontmost window at `point`, menus included.
    private func window(at point: CGPoint) throws -> (pid: pid_t, id: CGWindowID, bounds: CGRect) {
        let me = ProcessInfo.processInfo.processIdentifier
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let menuLayer = Int(CGWindowLevelForKey(.popUpMenuWindow))
        for w in windows {
            guard let layer = w[kCGWindowLayer as String] as? Int, layer == 0 || layer == menuLayer,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let id = w[kCGWindowNumber as String] as? CGWindowID,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict), bounds.contains(point) else { continue }
            return (pid, id, bounds)
        }
        throw Capture.Failure(errorDescription: "no window at \(point)")
    }

    /// For apps that offer Accessibility nothing to press.
    private func clickInBackground(at point: CGPoint, right: Bool = false) throws {
        let w = try window(at: point)
        try BackgroundClick.click(pid: w.pid, window: w.id, bounds: w.bounds, at: point, right: right)
        if right { menuOwner = w.pid }
        print("clicked in the background")
    }

    /// What is at `point` in the frontmost window there, and the app it belongs to.
    private func element(at point: CGPoint) throws -> (AXUIElement, pid_t) {
        let pid = try window(at: point).pid
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateApplication(pid), Float(point.x), Float(point.y), &found) == .success,
              let found else { throw Capture.Failure(errorDescription: "nothing at \(point)") }
        return (found, pid)
    }

    /// The right-click: opens the context menu of what is at `point`.
    private func showMenu(at point: CGPoint) throws {
        var (e, pid) = try element(at: point)
        for _ in 0..<12 {
            var names: CFArray?
            AXUIElementCopyActionNames(e, &names)
            if (names as? [String] ?? []).contains(kAXShowMenuAction) {
                menuOwner = pid
                let target = e
                // The app answers only once its menu is closed again: don't wait for it.
                DispatchQueue.global().async {
                    AXUIElementSetMessagingTimeout(target, 0.3)
                    AXUIElementPerformAction(target, kAXShowMenuAction as CFString)
                }
                print("menu of \(attribute(e, kAXRoleAttribute) as? String ?? "?")")
                return
            }
            guard let parent = attribute(e, kAXParentAttribute) else { break }
            e = parent as! AXUIElement
        }
        try clickInBackground(at: point, right: true)
    }

    /// Esc, sent to that app alone.
    private func dismissMenu() {
        guard let pid = menuOwner else { return }
        for down in [true, false] {
            CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down)?.postToPid(pid)
        }
        menuOwner = nil
    }

    /// Presses whatever is at `point` in the frontmost window there.
    private func press(at point: CGPoint) throws {
        var (e, _) = try element(at: point)
        for _ in 0..<12 {
            var names: CFArray?
            AXUIElementCopyActionNames(e, &names)
            let role = attribute(e, kAXRoleAttribute) as? String ?? "?"
            if (names as? [String] ?? []).contains(kAXPressAction), role != kAXStaticTextRole {
                print("press \(role): \(AXUIElementPerformAction(e, kAXPressAction as CFString).rawValue)")
                return
            }
            if role == kAXRowRole {
                print("select row: \(AXUIElementSetAttributeValue(e, kAXSelectedAttribute as CFString, kCFBooleanTrue).rawValue)")
                return
            }
            guard let parent = attribute(e, kAXParentAttribute) else { break }
            e = parent as! AXUIElement
        }
        try clickInBackground(at: point)
    }

    private func attribute(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &value) == .success ? value : nil
    }
}
