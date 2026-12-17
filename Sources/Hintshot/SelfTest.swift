import AppKit
import HintshotCore
import ImageIO
import UniformTypeIdentifiers

enum SelfTest {
    static func run(input: String, output: String, mode: HintSession.Mode, keys: String) -> Int32 {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: input) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            print("can't read \(input)"); return 1
        }
        let start = Date()
        guard let d = try? Detector.detect(image, scale: 2) else { print("detection failed"); return 1 }
        print(String(format: "detected in %.2fs: %d lines, %d words, %d phrases, %d icons",
                     Date().timeIntervalSince(start), d.lines.count, d.words.count, d.segments.count, d.icons.count))

        let session = HintSession(mode: mode)
        session.load(d)
        print("targets: \(session.targets.count), code lengths: \(Set(session.codes.map(\.count)).sorted())")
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

        let size = NSSize(width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2)
        let view = OverlayView(frame: NSRect(origin: .zero, size: size), session: session, pxPerPt: 2)
        view.background = image
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return 1 }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return 1 }
        do { try data.write(to: URL(fileURLWithPath: output)) } catch { print(error); return 1 }
        print("wrote \(output)")
        return 0
    }
}
