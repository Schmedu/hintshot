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

        // Same path as the app. HINTSHOT_PASS=quick stops after the quick pass: the first labels you'd see.
        let quickOnly = ProcessInfo.processInfo.environment["HINTSHOT_PASS"] == "quick"
        let session = HintSession(mode: mode, focusScreen: 0, screens: images.count)
        let start = Date(), passes = images.count * (quickOnly ? 1 : 2)
        let reader = ScreenReader(), ready = DispatchSemaphore(value: 0)
        let places = origins, box = Passes()
        reader.read(images.map { ($0, 2) }, first: 0) { i, pass, d in
            box.add((i, pass, d.placed(at: places[i], pointsPerPixel: 0.5, screen: i), Date().timeIntervalSince(start)))
            ready.signal()
        }
        for n in 0..<passes {
            ready.wait()
            let (i, pass, d, seconds) = box[n]
            let before = session.codes
            session.add(d, screen: i, pass: pass)
            print(String(format: "%.2fs  screen %d %@: %d words, %d phrases, %d icons → %d targets%@", seconds, i,
                         pass == .quick ? "quick" : "full ", d.words.count, d.segments.count, d.icons.count, session.targets.count,
                         Array(session.codes.prefix(before.count)) == before ? "" : "  CODES CHANGED"))
        }
        reader.cancel()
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

    /// Passes as they come in from the reader's queue.
    private final class Passes: @unchecked Sendable {
        typealias Pass = (Int, Detector.Pass, Detection, Double)
        private let lock = NSLock()
        private var list: [Pass] = []
        func add(_ p: Pass) { lock.lock(); list.append(p); lock.unlock() }
        subscript(_ n: Int) -> Pass { lock.lock(); defer { lock.unlock() }; return list[n] }
    }
}
