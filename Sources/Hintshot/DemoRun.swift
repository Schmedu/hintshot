import AppKit
import ApplicationServices
import HintshotCore

/// `Hintshot --demo <displayID> <step> <step> …` plays a scripted run on one screen, for
/// recording a demo while someone works on the others: the same capture, detection, codes and
/// overlay as the app, but nothing takes the keyboard, and the target is pressed through
/// Accessibility instead of with the real mouse.
///
/// Steps: `wait:<seconds>`, `hints` (open them), `pick:<text>` (type the code of the target that
/// reads like this, an exact match first), `pick:<text>@<n>` (the n-th such target), `list` (print the targets), `close`.
final class DemoRun: NSObject, NSApplicationDelegate {
    private let display: CGDirectDisplayID
    private let steps: [String]
    private var panel: OverlayPanel?
    private var view: OverlayView?
    private var session: HintSession?
    private var reader: ScreenReader?
    /// Pause between the two letters of a code: a relaxed typist.
    private let keyPause: Duration = .milliseconds(280)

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
        case "hints": try await open()
        case "pick": try await pick(arg)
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

    @MainActor private func pick(_ arg: String) async throws {
        guard let session else { throw Capture.Failure(errorDescription: "pick without hints") }
        // The quick pass misreads letters, so the name is looked up in what the full pass read;
        // the code is the one that has been on screen since the quick pass.
        while session.isReading { try await Task.sleep(for: .milliseconds(20)) }
        guard let d = session.detection else { return }
        let bits = arg.split(separator: "@").map(String.init)
        let named = d.segments.map { (text: $0.words.map { d.words[$0].text }.joined(separator: " "), rect: $0.rect) }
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
        let code = session.codes[i]
        print("“\(matches[n].text)” is \(code.uppercased())")
        for (i, c) in code.enumerated() {
            if i > 0 { try await Task.sleep(for: keyPause) }
            switch session.press(KeyPress(char: c)) {
            case .act(.click(let point, _)):
                close()
                try await Task.sleep(for: .milliseconds(50))
                try press(at: point)
                return
            default: view?.needsDisplay = true
            }
        }
    }

    // MARK: Pressing without the mouse

    /// Presses whatever is at `point` in the frontmost window there.
    private func press(at point: CGPoint) throws {
        let me = ProcessInfo.processInfo.processIdentifier
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let hit = windows.first { w in
            guard (w[kCGWindowLayer as String] as? Int) == 0, (w[kCGWindowOwnerPID as String] as? pid_t) != me,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict) else { return false }
            return bounds.contains(point)
        }
        guard let pid = hit?[kCGWindowOwnerPID as String] as? pid_t else {
            throw Capture.Failure(errorDescription: "no window at \(point)")
        }
        var found: AXUIElement?
        let app = AXUIElementCreateApplication(pid)
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &found) == .success, var e = found else {
            throw Capture.Failure(errorDescription: "nothing to press at \(point)")
        }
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
        throw Capture.Failure(errorDescription: "nothing pressable at \(point)")
    }

    private func attribute(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &value) == .success ? value : nil
    }
}
