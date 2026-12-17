import AppKit
import Carbon.HIToolbox
import HintshotCore
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static let hotKeyLabel = "⌥⇧Space"

    private var statusItem: NSStatusItem!
    private var hotKey: HotKey?
    private let toast = Toast()

    // The open overlay, if any.
    private var panel: OverlayPanel?
    private var view: OverlayView?
    private var session: HintSession?
    private var screen: NSScreen?
    private var displayBounds = CGRect.zero   // global points of the captured display
    private var ptPerPx: CGFloat = 0.5
    private var previousApp: NSRunningApplication?
    private var capturing = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(systemSymbolName: "character.textbox", accessibilityDescription: "Hintshot")
        image?.isTemplate = true
        statusItem.button?.image = image
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        hotKey = HotKey(keyCode: kVK_Space, modifiers: optionKey | shiftKey, id: 1) { [weak self] in
            self?.toggle(.click)
        }
        if hotKey == nil {
            toast.show("Hintshot: \(Self.hotKeyLabel) is taken by another app. Use the menu bar icon.", seconds: 5)
        }
        if !CGPreflightScreenCaptureAccess() {
            toast.show("Hintshot needs Screen Recording. Allow it in System Settings, then reopen Hintshot.", seconds: 6)
            CGRequestScreenCaptureAccess()
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let show = NSMenuItem(title: "Show Hints   \(Self.hotKeyLabel)", action: #selector(showClick), keyEquivalent: "")
        menu.addItem(show)
        menu.addItem(NSMenuItem(title: "Copy Text   (V inside the hints)", action: #selector(showCopy), keyEquivalent: ""))
        menu.addItem(.separator())

        let screenOK = CGPreflightScreenCaptureAccess()
        let inputOK = Input.allowed
        let sr = NSMenuItem(title: screenOK ? "Screen Recording: allowed" : "Screen Recording: not allowed — open Settings…",
                            action: screenOK ? nil : #selector(openScreenSettings), keyEquivalent: "")
        sr.state = screenOK ? .on : .off
        menu.addItem(sr)
        let ax = NSMenuItem(title: inputOK ? "Accessibility (clicking): allowed" : "Accessibility (clicking): not allowed — open Settings…",
                            action: inputOK ? nil : #selector(openAccessibilitySettings), keyEquivalent: "")
        ax.state = inputOK ? .on : .off
        menu.addItem(ax)
        menu.addItem(.separator())

        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(NSMenuItem(title: "Quit Hintshot", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        for item in menu.items where item.action != #selector(NSApplication.terminate(_:)) { item.target = self }
    }

    @objc private func showClick() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.toggle(.click) } }
    @objc private func showCopy() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.toggle(.copy) } }

    @objc private func openScreenSettings() {
        CGRequestScreenCaptureAccess()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    @objc private func openAccessibilitySettings() {
        CGRequestPostEventAccess()
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            toast.show("Open at Login failed: \(error.localizedDescription)")
        }
    }

    // MARK: Overlay

    private func toggle(_ mode: HintSession.Mode) {
        if panel != nil { close(restoreFocus: true); return }
        guard !capturing else { return }
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            toast.show("Allow Hintshot under Screen Recording in System Settings, then quit and reopen it.", seconds: 5)
            return
        }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main,
              let id = screen.displayID else { return }
        let scale = screen.backingScaleFactor
        previousApp = NSWorkspace.shared.frontmostApplication
        capturing = true
        Task { @MainActor in
            defer { self.capturing = false }
            do {
                let image = try await Capture.display(id, scale: scale)
                self.open(image, on: screen, display: id, scale: scale, mode: mode)
            } catch {
                self.toast.show("Couldn't capture the screen: \(error.localizedDescription)", on: screen, seconds: 4)
            }
        }
    }

    private func open(_ image: CGImage, on screen: NSScreen, display: CGDirectDisplayID, scale: CGFloat, mode: HintSession.Mode) {
        let session = HintSession(mode: mode)
        let panel = OverlayPanel(screen: screen)
        let view = OverlayView(frame: NSRect(origin: .zero, size: screen.frame.size), session: session,
                               pxPerPt: CGFloat(image.width) / screen.frame.width)
        view.onKey = { [weak self] e in self?.handle(e) }
        view.onMouseDown = { [weak self] in self?.close(restoreFocus: false) }
        panel.contentView = view
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)
        // A non-activating panel normally gets the keys; if it didn't become key, activate as a fallback.
        DispatchQueue.main.async {
            if !panel.isKeyWindow {
                NSApp.activate(ignoringOtherApps: true)
                panel.makeKeyAndOrderFront(nil)
                panel.makeFirstResponder(view)
            }
        }

        self.panel = panel; self.view = view; self.session = session; self.screen = screen
        displayBounds = CGDisplayBounds(display)
        ptPerPx = displayBounds.width / CGFloat(image.width)

        DispatchQueue.global(qos: .userInitiated).async {
            let detection = (try? Detector.detect(image, scale: scale)) ?? Detection()
            DispatchQueue.main.async {
                guard self.session === session else { return }
                session.load(detection)
                view.needsDisplay = true
            }
        }
    }

    private func close(restoreFocus: Bool) {
        panel?.orderOut(nil)
        panel = nil; view = nil; session = nil
        if restoreFocus, let app = previousApp, app != NSRunningApplication.current { app.activate() }
    }

    private func handle(_ event: NSEvent) {
        guard let session else { return }
        switch session.press(KeyPress(event)) {
        case .ignored: break
        case .redraw: view?.needsDisplay = true
        case .cancel: close(restoreFocus: true)
        case .act(let action):
            let screen = self.screen
            close(restoreFocus: !isClick(action))
            // Let the overlay leave the screen before acting on what's underneath.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { self.perform(action, on: screen) }
        }
    }

    private func isClick(_ a: HintSession.Action) -> Bool {
        if case .copy = a { return false } else { return true }
    }

    private func global(_ px: CGPoint) -> CGPoint {
        CGPoint(x: displayBounds.minX + px.x * ptPerPx, y: displayBounds.minY + px.y * ptPerPx)
    }

    private func perform(_ action: HintSession.Action, on screen: NSScreen?) {
        if case .copy(let text) = action {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            toast.show("Copied “\(preview(text))”", on: screen)
            return
        }
        guard Input.allowed else {
            CGRequestPostEventAccess()
            toast.show("To click, allow Hintshot under Accessibility in System Settings.", on: screen, seconds: 5)
            return
        }
        switch action {
        case .click(let p, let kind):
            Input.click(at: global(p), kind)
        case .selectInApp(let a, let b):
            Input.drag(from: global(a), to: global(b))
            Input.commandC()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                let text = NSPasteboard.general.string(forType: .string) ?? ""
                self.toast.show("Selected in the app · copied “\(self.preview(text))”", on: screen)
            }
        case .copy:
            break
        }
    }

    private func preview(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ⏎ ")
        return flat.count > 70 ? String(flat.prefix(70)) + "…" : flat
    }
}
