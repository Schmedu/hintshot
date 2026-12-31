import AppKit
import CoreText
import Testing
@testable import HintshotCore

// MARK: Hint codes

@Test(arguments: [1, 5, 14, 15, 100, 196, 197, 500])
func codesArePrefixFreeAndShort(count: Int) {
    let codes = Hints.codes(count: count)
    #expect(codes.count == count)
    #expect(Set(codes).count == count)
    for a in codes { for b in codes where a != b { #expect(!b.hasPrefix(a)) } }
    let longest = codes.map(\.count).max() ?? 0
    #expect(longest <= (count <= 14 ? 1 : count <= 196 ? 2 : 3))
}

// MARK: Hotkey

@Test func hotkeysAreReadFromText() throws {
    let space = try #require(HotKeyCombo("Opt + Shift + Space"))
    #expect(space.keyCode == 49 && space.modifiers == [.option, .shift] && space.label == "⌥⇧Space")
    #expect(HotKeyCombo("ctrl+opt+shift+cmd+f") == .standard)
    #expect(HotKeyCombo.standard.keyCode == 3 && HotKeyCombo.standard.label == "Hyper+F")
    #expect(HotKeyCombo("f13")?.label == "F13")
}

@Test(arguments: ["", "f", "shift+f", "cmd", "cmd+", "opt+nope", "hipper+f"])
func hotkeysThatWouldBreakTypingOrMakeNoSenseAreRefused(text: String) {
    #expect(HotKeyCombo(text) == nil)
}

// MARK: Copy text widening

@Test func sliceWidensToWhitespace() {
    #expect(CopyText.slice("Pay $47/monthly now", from: 5, to: 7) == "$47/monthly")
    #expect(CopyText.slice("know what you'll pay.", from: 17, to: 20) == "pay.")
    #expect(CopyText.slice("one", from: 0, to: 3) == "one")
}

// MARK: End to end on a rendered image (real OCR)

/// Two columns of text at Retina size, like two cards side by side.
private func twoColumns() -> CGImage {
    columns([("Alpha beta gamma", "Zeta eta theta"), ("Delta epsilon", "Omega kappa"), ("Lambda mu", "Nu xi omicron")])
}

private func columns(_ rows: [(String, String)]) -> CGImage {
    let W = 1800, H = 520
    let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
    let font = CTFontCreateWithName("Helvetica" as CFString, 40, nil)
    for (i, row) in rows.enumerated() {
        for (x, text) in [(80, row.0), (1000, row.1)] {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                kCTFontAttributeName as NSAttributedString.Key: font,
                kCTForegroundColorAttributeName as NSAttributedString.Key: CGColor(red: 0, green: 0, blue: 0, alpha: 1)]))
            ctx.textPosition = CGPoint(x: x, y: H - 120 - i * 130)
            CTLineDraw(line, ctx)
        }
    }
    return ctx.makeImage()!
}

private func word(_ text: String, _ d: Detection) throws -> Int {
    try #require(d.words.firstIndex { $0.text.lowercased() == text.lowercased() })
}

@Test func copyStaysInsideOneColumn() throws {
    let d = try Detector.detect(twoColumns(), scale: 2)
    let text = CopyText.text(from: try word("beta", d), to: try word("mu", d), in: d)
    #expect(text == "beta gamma\nDelta epsilon\nLambda mu")
    // Picking the end first gives the same text.
    #expect(CopyText.text(from: try word("mu", d), to: try word("beta", d), in: d) == text)
}

@Test func sessionCopyFlow() throws {
    let d = try Detector.detect(twoColumns(), scale: 2)
    let s = HintSession(mode: .copy)
    s.load(d)
    func code(_ w: String) throws -> String {
        let i = try word(w, d)
        let t = try #require(s.targets.firstIndex { if case .word(i) = $0.kind { return true } else { return false } })
        return s.codes[t]
    }
    var last = HintSession.Outcome.ignored
    for c in try code("eta") + code("kappa") { last = s.press(KeyPress(char: c)) }
    #expect(last == .act(.copy("eta theta\nOmega kappa")))
}

@Test func clickModeTargetsPhrasesAndTabSplitsWords() throws {
    let d = try Detector.detect(twoColumns(), scale: 2)
    let s = HintSession(mode: .click)
    s.load(d)
    #expect(s.targets.count == 6)            // one per phrase
    _ = s.press(KeyPress(special: .tab))
    #expect(s.targets.count == d.words.count) // one per word
    let first = s.codes[0]
    var last = HintSession.Outcome.ignored
    for c in first { last = s.press(KeyPress(char: c, shift: true)) }
    guard case .act(.click(_, .right)) = last else { Issue.record("expected a right-click, got \(last)"); return }
}

@Test func eachPhraseHasOneHintAfterBothPasses() throws {
    let image = columns([("@sample_account", "Business & finance"), ("Replying to @someone", "src/main/app")])
    let s = HintSession(mode: .click)
    for pass in [Detector.Pass.quick, .full] {
        s.add(try Detector.detect(image, scale: 2, pass: pass).placed(at: .zero, pointsPerPixel: 0.5, screen: 0), screen: 0, pass: pass)
        #expect(s.targets.count == 4)   // no extra ones for @, & and /
    }
}

// MARK: Several screens

/// The two-column image twice, as two Retina screens side by side.
private func twoScreens() throws -> Detection {
    let image = twoColumns()
    let one = try Detector.detect(image, scale: 2)
    return .merged([one.placed(at: .zero, pointsPerPixel: 0.5, screen: 0),
                    one.placed(at: CGPoint(x: 900, y: 0), pointsPerPixel: 0.5, screen: 1)])
}

@Test func mergedScreensKeepTheirOwnCoordinates() throws {
    let d = try twoScreens()
    #expect(d.words.count % 2 == 0)
    let half = d.words.count / 2
    #expect(d.words[0].screen == 0 && d.words[half].screen == 1)
    #expect(abs(d.words[half].rect.minX - d.words[0].rect.minX - 900) < 0.01)
    #expect(d.words[half].line == d.words[0].line + d.lines.count / 2)
}

@Test func focusedScreenGetsTheShortestCodes() throws {
    let d = try twoScreens()
    let s = HintSession(mode: .copy, focusScreen: 1)
    s.load(d)
    let focused = s.codes.indices.filter { s.targets[$0].screen == 1 }.map { s.codes[$0].count }
    let other = s.codes.indices.filter { s.targets[$0].screen == 0 }.map { s.codes[$0].count }
    #expect(focused.max()! <= other.min()!)
}

@Test func copyStartNarrowsHintsToItsScreen() throws {
    let d = try twoScreens()
    let s = HintSession(mode: .copy, focusScreen: 0)
    s.load(d)
    let onScreen1 = try #require(s.targets.indices.first { s.targets[$0].screen == 1 })
    for c in s.codes[onScreen1] { _ = s.press(KeyPress(char: c)) }
    #expect(s.copyStart != nil)
    #expect(s.targets.allSatisfy { $0.screen == 1 })
    _ = s.press(KeyPress(special: .backspace))   // un-pick: both screens again
    #expect(Set(s.targets.map(\.screen)) == [0, 1])
}

// MARK: Hints that arrive in batches

/// A made-up reading: one phrase of one word per rect.
private func reading(_ rects: [CGRect], screen: Int) -> Detection {
    var d = Detection()
    for (i, r) in rects.enumerated() {
        d.lines.append(Line(text: "w\(i)", rect: r, words: [i], screen: screen))
        d.words.append(Word(text: "w\(i)", rect: r, line: i, range: NSRange(location: 0, length: 2), screen: screen))
        d.segments.append(Segment(rect: r, words: [i], screen: screen))
    }
    return d
}

private func grid(_ n: Int, screen: Int, y: CGFloat = 0) -> [CGRect] {
    (0..<n).map { CGRect(x: CGFloat(screen) * 5000 + CGFloat($0 % 20) * 100, y: y + CGFloat($0 / 20) * 40, width: 60, height: 20) }
}

@Test(arguments: [1, 2, 3, 4], [0, 1, 30, 300])
func laterBatchesNeverChangeACode(screens: Int, perScreen: Int) {
    for mode in [HintSession.Mode.click, .copy] {
        let s = HintSession(mode: mode, focusScreen: 0, screens: screens)
        for pass in [Detector.Pass.quick, .full] {
            for i in 0..<screens {
                let before = s.codes
                // The full pass sees the same targets and a few the quick one missed.
                let rects = grid(perScreen, screen: i) + (pass == .full ? grid(7, screen: i, y: 2000) : [])
                s.add(reading(rects, screen: i), screen: i, pass: pass)
                #expect(Array(s.codes.prefix(before.count)) == before)
                #expect(s.codes.count == s.targets.count)
            }
        }
        #expect(!s.isReading)
        #expect(s.targets.count == screens * (perScreen + 7))   // nothing missing, nothing twice
        let sorted = s.codes.sorted()                           // prefix-free: a prefix would sort right before
        for (a, b) in zip(sorted, sorted.dropFirst()) { #expect(!b.hasPrefix(a)) }
    }
}

@Test func typingGoesOnWhileMoreHintsArrive() {
    let s = HintSession(mode: .click, focusScreen: 0, screens: 2)
    s.add(reading(grid(100, screen: 0), screen: 0), screen: 0, pass: .quick)
    let i = s.codes.firstIndex { $0.count == 2 }!, code = Array(s.codes[i]), target = s.targets[i].rect
    #expect(s.press(KeyPress(char: code[0])) == .redraw)
    s.add(reading(grid(100, screen: 1), screen: 1), screen: 1, pass: .quick)
    #expect(s.typed == String(code[0]))
    #expect(s.press(KeyPress(char: code[1])) == .act(.click(CGPoint(x: target.midX, y: target.midY), .left)))
}

@Test func copyWaitsForTheFullText() {
    let s = HintSession(mode: .click, focusScreen: 0, screens: 2)
    #expect(s.press(KeyPress(char: "v")) == .redraw)   // V works before anything is read
    s.add(reading(grid(5, screen: 0), screen: 0), screen: 0, pass: .quick)
    #expect(s.targets.isEmpty)
    s.add(reading(grid(5, screen: 0), screen: 0), screen: 0, pass: .full)
    #expect(s.targets.count == 5)
    for c in s.codes[0] { _ = s.press(KeyPress(char: c)) }
    #expect(s.copyStart != nil)
    s.add(reading(grid(5, screen: 1), screen: 1), screen: 1, pass: .full)
    #expect(s.targets.allSatisfy { $0.screen == 0 })    // a word is picked: its screen only
    _ = s.press(KeyPress(special: .backspace))
    #expect(s.targets.count == 10)
}

/// One phrase out of several words, and icons, on one screen.
private func row(_ words: [(String, CGRect)], icons: [CGRect] = []) -> Detection {
    var d = Detection(), at = 0
    let rect = words.dropFirst().reduce(words.first?.1 ?? .zero) { $0.union($1.1) }
    if !words.isEmpty {
        d.lines = [Line(text: words.map(\.0).joined(separator: " "), rect: rect, words: Array(words.indices))]
        d.segments = [Segment(rect: rect, words: Array(words.indices))]
    }
    for (text, r) in words {
        d.words.append(Word(text: text, rect: r, line: 0, range: NSRange(location: at, length: text.utf16.count)))
        at += text.utf16.count + 1
    }
    d.icons = icons.map { Icon(rect: $0) }
    return d
}

@Test func aPieceOfAHintedPhraseGetsNoSecondHint() {
    let s = HintSession(mode: .click)
    // "Robin Sample ✓ and 35 others": one phrase for the quick pass…
    s.add(row([("Robin", CGRect(x: 546, y: 466, width: 40, height: 15)), ("Sample", CGRect(x: 590, y: 466, width: 40, height: 15)),
               ("and", CGRect(x: 652, y: 466, width: 30, height: 15)), ("others", CGRect(x: 686, y: 466, width: 186, height: 15))]),
          screen: 0, pass: .quick)
    let codes = s.codes
    // …the full one cuts it at the badge, and draws looser boxes.
    s.add(row([("Robin", CGRect(x: 542, y: 462, width: 44, height: 20)), ("Sample", CGRect(x: 588, y: 462, width: 44, height: 20))],
              icons: [CGRect(x: 634, y: 466, width: 14, height: 14)]), screen: 0, pass: .full)
    #expect(s.codes == codes)
}

@Test func anIconReadAsALetterGetsItsOwnHintBesideTheText() throws {
    let s = HintSession(mode: .click)
    let text = CGRect(x: 86, y: 430, width: 114, height: 12)
    s.add(row([("O", CGRect(x: 71, y: 430, width: 8, height: 12)), ("Inbox", text)]), screen: 0, pass: .quick)
    let code = s.codes[0], ring = CGRect(x: 69, y: 431, width: 11, height: 11)
    s.add(row([], icons: [ring]), screen: 0, pass: .full)
    try #require(s.targets.count == 2)
    #expect(s.codes[0] == code)
    #expect(s.targets[0].rect == text)      // the phrase's label moves off the ring
    #expect(s.targets[1].rect == ring)
}

@Test func quickPassFindsThePhrases() throws {
    let d = try Detector.detect(twoColumns(), scale: 2, pass: .quick)
    #expect(d.segments.count == 6)
}

private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func add(_ s: String) { lock.lock(); list.append(s); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return list }
}

@Test func readerStartsWithTheFocusedScreenAndStopsWhenCancelled() async throws {
    let image = twoColumns(), log = Log(), reader = ScreenReader()
    await withCheckedContinuation { done in
        reader.read([(image, 2), (image, 2)], first: 1) { i, pass, _ in
            log.add("\(pass)\(i)")
            if log.all.count == 4 { done.resume() }
        }
    }
    #expect(log.all == ["quick1", "quick0", "full1", "full0"])

    let stopped = Log(), second = ScreenReader()
    await withCheckedContinuation { done in
        second.read([(image, 2), (image, 2)], first: 0) { i, pass, _ in
            stopped.add("\(pass)\(i)"); second.cancel(); done.resume()
        }
    }
    try await Task.sleep(for: .milliseconds(500))
    #expect(stopped.all == ["quick0"])
}
