import AppKit

/// A short message at the bottom of a screen that fades by itself.
final class Toast {
    private var panel: NSPanel?
    private var hide: DispatchWorkItem?

    func show(_ message: String, on screen: NSScreen? = nil, seconds: Double = 2) {
        hide?.cancel()
        panel?.orderOut(nil)
        guard let screen = screen ?? NSScreen.main else { return }

        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 2
        label.preferredMaxLayoutWidth = 560
        let fit = label.fittingSize
        let size = NSSize(width: min(fit.width, 560) + 32, height: fit.height + 18)

        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .screenSaver
        p.isOpaque = false
        p.backgroundColor = .clear
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let bg = NSView(frame: NSRect(origin: .zero, size: size))
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.82).cgColor
        bg.layer?.cornerRadius = size.height / 2
        label.frame = NSRect(x: 16, y: 9, width: size.width - 32, height: fit.height)
        bg.addSubview(label)
        p.contentView = bg
        let f = screen.visibleFrame
        p.setFrameOrigin(NSPoint(x: f.midX - size.width / 2, y: f.minY + 60))
        p.orderFrontRegardless()
        panel = p

        let work = DispatchWorkItem { [weak self, weak p] in
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; p?.animator().alphaValue = 0 },
                                                 completionHandler: { p?.orderOut(nil); if self?.panel === p { self?.panel = nil } })
        }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}
