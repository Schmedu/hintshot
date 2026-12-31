import AppKit
import Carbon.HIToolbox
import HintshotCore
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    /// `defaults write com.schmedu.hintshot hotkey "opt+shift+space"`, else Hyper+F
    /// (⌃⌥⇧⌘F; Hyper is what Karabiner and others put on Caps Lock).
    private let hotKeyText = UserDefaults.standard.string(forKey: "hotkey")
    private lazy var combo = hotKeyText.flatMap(HotKeyCombo.init) ?? .standard
    private var statusItem: NSStatusItem!
    private var hotKey: HotKey?
    private let toast = Toast()

    // The open hints, if any: one panel per screen, one session across them.
    private var panels: [OverlayPanel] = []
    /// One panel per display, kept between openings: macOS sometimes holds up the first drawing
    /// of a new full-screen window for half a second, not that of one it knows.
    private var keptPanels: [CGDirectDisplayID: OverlayPanel] = [:]
    private var views: [OverlayView] = []
    private var session: HintSession?
    private var screens: [NSScreen] = []
    private var previousApp: NSRunningApplication?
    private var capturing = false
    private var keyTap: KeyTap?
    private var reader: ScreenReader?
    private var idleClose: DispatchWorkItem?
    private var closedAt = Date.distantPast

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(systemSymbolName: "character.textbox", accessibilityDescription: "Hintshot")
        image?.isTemplate = true
        statusItem.button?.image = image
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        hotKey = HotKey(keyCode: combo.keyCode, modifiers: combo.modifiers.carbon, id: 1) { [weak self] in
            self?.toggle(.click)
        }
        log.notice("hotkey \(self.combo.label, privacy: .public) registered: \(self.hotKey != nil, privacy: .public)")
        if hotKey == nil {
            toast.show("Hintshot: \(combo.label) is taken by another app. Use the menu bar icon.", seconds: 5)
        } else if let hotKeyText, HotKeyCombo(hotKeyText) == nil {
            toast.show("Hintshot can't read the hotkey “\(hotKeyText)”, so it uses \(combo.label).", seconds: 5)
        }
        ScreenReader.warmUp()
        if !CGPreflightScreenCaptureAccess() {
            toast.show("Hintshot needs Screen Recording. Allow it in System Settings, then reopen Hintshot.", seconds: 6)
            CGRequestScreenCaptureAccess()
        }
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let show = NSMenuItem(title: "Show Hints   \(combo.label)", action: #selector(showClick), keyEquivalent: "")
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

    private var isOpen: Bool { !panels.isEmpty }

    private func toggle(_ mode: HintSession.Mode) {
        if isOpen { close(restoreFocus: true); return }
        // The tap may already have closed the hints on this same key press.
        guard !capturing, Date().timeIntervalSince(closedAt) > 0.4 else { return }
        guard CGPreflightScreenCaptureAccess() else {
            CGRequestScreenCaptureAccess()
            toast.show("Allow Hintshot under Screen Recording in System Settings, then quit and reopen it.", seconds: 5)
            return
        }
        let screens = NSScreen.screens.filter { $0.displayID != nil }
        guard !screens.isEmpty else { return }
        previousApp = NSWorkspace.shared.frontmostApplication
        let focus = focusedScreen(screens)
        let pressed = Date()
        capturing = true
        Task { @MainActor in
            defer { self.capturing = false }
            do {
                let images = try await Capture.displays(screens.map { ($0.displayID!, $0.backingScaleFactor) })
                self.open(images, on: screens, focus: focus, mode: mode, pressed: pressed)
            } catch {
                self.toast.show("Couldn't capture the screen: \(error.localizedDescription)", on: screens[focus], seconds: 4)
            }
        }
    }

    /// The screen of the active app's frontmost window (where the keyboard is), else the mouse's.
    private func focusedScreen(_ screens: [NSScreen]) -> Int {
        if let pid = previousApp?.processIdentifier,
           let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for w in windows where (w[kCGWindowOwnerPID as String] as? pid_t) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
                guard let dict = w[kCGWindowBounds as String] as? NSDictionary,
                      let bounds = CGRect(dictionaryRepresentation: dict) else { continue }
                let centre = CGPoint(x: bounds.midX, y: bounds.midY)
                if let i = screens.firstIndex(where: { CGDisplayBounds($0.displayID!).contains(centre) }) { return i }
            }
        }
        let mouse = NSEvent.mouseLocation
        return screens.firstIndex { NSMouseInRect(mouse, $0.frame, false) } ?? 0
    }

    private func open(_ images: [CGImage], on screens: [NSScreen], focus: Int, mode: HintSession.Mode, pressed: Date) {
        let session = HintSession(mode: mode, focusScreen: focus, screens: screens.count)
        let bounds = screens.map { CGDisplayBounds($0.displayID!) }   // global points, origin top-left
        var panels: [OverlayPanel] = [], views: [OverlayView] = []
        for (i, screen) in screens.enumerated() {
            let panel = keptPanels[screen.displayID!] ?? OverlayPanel(screen: screen)
            panel.setFrame(screen.frame, display: false)   // the display may have moved
            panel.ignoresMouseEvents = false
            let view = OverlayView(frame: NSRect(origin: .zero, size: screen.frame.size), session: session,
                                   origin: bounds[i].origin, screenIndex: i)
            panel.contentView = view
            panels.append(panel); views.append(view)
        }
        keptPanels = Dictionary(uniqueKeysWithValues: zip(screens.map { $0.displayID! }, panels))   // drops displays that are gone

        // Preferred: an event tap reads the keys, the overlay never takes focus, so the app
        // underneath stays key and a click lands like a real one (a window that lost focus
        // spends the first click on getting it back, and buttons like System Settings' ‹ ignore it).
        let tap = KeyTap()
        tap.onKey = { [weak self] e in self?.handle(e) }
        tap.onMouseDown = { [weak self] in self?.close(restoreFocus: false) }
        if Input.allowed, tap.start() {
            keyTap = tap
            for p in panels { p.ignoresMouseEvents = true; p.orderFrontRegardless() }
            log.notice("hints open on \(screens.count, privacy: .public) screen(s), focus \(focus, privacy: .public), keys via event tap")
        } else {
            // No Accessibility yet: the focused screen's overlay has to take the keys itself.
            for v in views {
                v.onKey = { [weak self] e in self?.handle(e) }
                v.onMouseDown = { [weak self] in self?.close(restoreFocus: false) }
            }
            for (i, p) in panels.enumerated() where i != focus { p.orderFrontRegardless() }
            let (panel, view) = (panels[focus], views[focus])
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(view)
            DispatchQueue.main.async {
                if !panel.isKeyWindow {
                    NSApp.activate(ignoringOtherApps: true)
                    panel.makeKeyAndOrderFront(nil)
                    panel.makeFirstResponder(view)
                }
            }
            log.notice("hints open, keys via key window (no Accessibility)")
        }
        resetIdleClose()
        self.panels = panels; self.views = views; self.session = session; self.screens = screens

        // Labels go up as soon as the quick pass has the focused screen; everything after adds to them.
        let pointsPerPixel = images.indices.map { bounds[$0].width / CGFloat(images[$0].width) }
        let reader = ScreenReader()
        self.reader = reader
        reader.read(images.indices.map { (images[$0], screens[$0].backingScaleFactor) }, first: focus) { i, pass, d in
            let d = d.placed(at: bounds[i].origin, pointsPerPixel: pointsPerPixel[i], screen: i)
            let read = Date().timeIntervalSince(pressed)
            DispatchQueue.main.async {
                guard self.session === session else { return }
                session.add(d, screen: i, pass: pass)
                views[i].needsDisplay = true   // the others keep what they show
                log.notice("screen \(i, privacy: .public)\(i == focus ? " (focus)" : "", privacy: .public) \(pass == .quick ? "quick" : "full", privacy: .public) read \(read, format: .fixed(precision: 2), privacy: .public)s, labelled \(Date().timeIntervalSince(pressed), format: .fixed(precision: 2), privacy: .public)s after the key, \(session.targets.count, privacy: .public) targets")
            }
        }
    }

    private func close(restoreFocus: Bool) {
        guard isOpen else { return }
        keyTap?.stop(); keyTap = nil
        reader?.cancel(); reader = nil
        idleClose?.cancel(); idleClose = nil
        for p in panels { p.orderOut(nil); p.contentView = nil }
        panels = []; views = []; session = nil
        closedAt = Date()
        // Only the fallback moved focus away; with the tap there is nothing to give back.
        if restoreFocus, let app = previousApp, app != NSRunningApplication.current, NSApp.isActive { app.activate() }
    }

    /// Safety net: the tap holds the keyboard, so hints left open close themselves after a minute.
    private func resetIdleClose() {
        idleClose?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.close(restoreFocus: true) }
        idleClose = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: work)
    }

    private func handle(_ event: NSEvent) {
        guard let session else { return }
        resetIdleClose()
        // The tap sees the hotkey before Carbon does: it closes the hints
        // (checked before the session, which would read Hyper+F as ⇧+f, a right-click hint).
        if event.keyCode == UInt16(combo.keyCode), event.modifierFlags.contains(combo.modifiers.flags) {
            close(restoreFocus: true); return
        }
        // Where to show a toast: the screen the copied text was on, else the focused one.
        let screenIndex = session.copyStart.flatMap { session.detection?.words[$0].screen } ?? session.focusScreen
        let screen = screens.indices.contains(screenIndex) ? screens[screenIndex] : nil
        switch session.press(KeyPress(event)) {
        case .ignored: break
        case .redraw: for v in views { v.needsDisplay = true }
        case .cancel: close(restoreFocus: true)
        case .act(let action):
            close(restoreFocus: !isClick(action))
            // Let the overlay leave the screen before acting on what's underneath.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.perform(action, on: screen) }
        }
    }

    private func isClick(_ a: HintSession.Action) -> Bool {
        if case .copy = a { return false } else { return true }
    }

    /// Points in actions are already global display points.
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
        case .click(let point, let kind):
            Input.queue.async { Input.click(at: point, kind) }
        case .selectInApp(let from, let to):
            Input.queue.async {
                Input.drag(from: from, to: to)
                Input.commandC()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    let text = NSPasteboard.general.string(forType: .string) ?? ""
                    self.toast.show("Selected in the app · copied “\(self.preview(text))”", on: screen)
                }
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

private extension HotKeyCombo.Modifiers {
    var carbon: Int {
        (contains(.control) ? controlKey : 0) | (contains(.option) ? optionKey : 0)
            | (contains(.shift) ? shiftKey : 0) | (contains(.command) ? cmdKey : 0)
    }

    var flags: NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        if contains(.control) { f.insert(.control) }
        if contains(.option) { f.insert(.option) }
        if contains(.shift) { f.insert(.shift) }
        if contains(.command) { f.insert(.command) }
        return f
    }
}
