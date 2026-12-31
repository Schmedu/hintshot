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
        let panel = OverlayPanel(screen: screen)
        let view = OverlayView(frame: NSRect(origin: .zero, size: screen.frame.size), session: session,
                               origin: bounds.origin, screenIndex: 0)
        panel.contentView = view
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()
        (self.panel, self.view, self.session) = (panel, view, session)

        let started = Date()
        let found = try await Task.detached(priority: .userInitiated) {
            try Detector.detect(image, scale: scale)
        }.value
        session.load(.merged([found.placed(at: bounds.origin, pointsPerPixel: bounds.width / CGFloat(image.width), screen: 0)]))
        view.needsDisplay = true
        print(String(format: "read in %.2fs, %d targets", Date().timeIntervalSince(started), session.targets.count))
    }

    private func close() {
        panel?.orderOut(nil)
        (panel, view, session) = (nil, nil, nil)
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
        let bits = arg.split(separator: "@").map(String.init)
        let exact = session.targets.indices.filter { label($0).caseInsensitiveCompare(bits[0]) == .orderedSame }
        let matches = exact.isEmpty
            ? session.targets.indices.filter { label($0).localizedCaseInsensitiveContains(bits[0]) } : exact
        let n = bits.count > 1 ? (Int(bits[1]) ?? 1) - 1 : 0
        guard matches.indices.contains(n) else {
            throw Capture.Failure(errorDescription: "no target reads “\(bits[0])”")
        }
        let code = session.codes[matches[n]]
        print("“\(label(matches[n]))” is \(code.uppercased())")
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
