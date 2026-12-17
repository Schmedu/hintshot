import AppKit
import HintshotCore
import ImageIO
import UniformTypeIdentifiers

enum SelfTest {
    /// `inputs`: one or more Retina screenshots, comma-separated; they act as screens placed
    /// side by side, all read at once like the app does. The first is the focused screen and
    /// the one rendered.
    static func run(input: String, output: String, mode: HintSession.Mode, keys: String) -> Int32 {
        var images: [CGImage] = []
        for path in input.split(separator: ",").map(String.init) {
            guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                print("can't read \(path)"); return 1
            }
            images.append(image)
        }
        // Screens side by side in points (pixels / 2).
        var origins: [CGPoint] = [], x: CGFloat = 0
        for image in images { origins.append(CGPoint(x: x, y: 0)); x += CGFloat(image.width) / 2 }

        let start = Date()
        var parts = [Detection?](repeating: nil, count: images.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: images.count) { i in
            let d = (try? Detector.detect(images[i], scale: 2))?.placed(at: origins[i], pointsPerPixel: 0.5, screen: i)
            lock.lock(); parts[i] = d; lock.unlock()
        }
        let d = Detection.merged(parts.compactMap { $0 })
        print(String(format: "read %d screen(s) in %.2fs: %d lines, %d words, %d phrases, %d icons",
                     images.count, Date().timeIntervalSince(start), d.lines.count, d.words.count, d.segments.count, d.icons.count))

        let session = HintSession(mode: mode, focusScreen: 0)
        session.load(d)
        func lengths() -> String {
            images.indices.map { s in
                let l = session.codes.indices.filter { session.targets[$0].screen == s }.map { session.codes[$0].count }
                return "screen \(s): \(l.count) targets, code lengths \(Set(l).sorted())"
            }.joined(separator: " · ")
        }
        print(lengths())
        var chars = Array(keys.replacingOccurrences(of: "\\t", with: "\t")
            .replacingOccurrences(of: "\\r", with: "\r").replacingOccurrences(of: "\\b", with: "\u{8}"))
        while !chars.isEmpty {
            let c = chars.removeFirst()
            var k = KeyPress()
            switch c {
            case "\t": k.special = .tab
            case "\r": k.special = .enter
            case "\u{8}": k.special = .backspace
            default: k.char = Character(c.lowercased()); k.shift = c.isUppercase
            }
            print("key \(c.debugDescription) → \(session.press(k))")
        }
        if !keys.isEmpty { print("after keys: " + lengths()) }

        // HINTSHOT_SCREEN=n renders another screen than the first.
        let n = min(images.count - 1, Int(ProcessInfo.processInfo.environment["HINTSHOT_SCREEN"] ?? "") ?? 0)
        let size = NSSize(width: CGFloat(images[n].width) / 2, height: CGFloat(images[n].height) / 2)
        let view = OverlayView(frame: NSRect(origin: .zero, size: size), session: session, origin: origins[n], screenIndex: n)
        view.background = images[n]
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return 1 }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return 1 }
        do { try data.write(to: URL(fileURLWithPath: output)) } catch { print(error); return 1 }
        print("wrote \(output)")
        return 0
    }
}
