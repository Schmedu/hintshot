import CoreGraphics
import Foundation

/// A key press as the overlay sees it. Letters come lowercased; the modifiers held
/// on the key that completes a hint pick the kind of click.
public struct KeyPress: Sendable {
    public enum Special: Sendable { case escape, backspace, tab, enter }
    public var char: Character?
    public var special: Special?
    public var shift = false, option = false, command = false

    public init(char: Character? = nil, special: Special? = nil,
                shift: Bool = false, option: Bool = false, command: Bool = false) {
        self.char = char; self.special = special
        self.shift = shift; self.option = option; self.command = command
    }
}

/// One round of hints over one or more screens: which targets have which codes,
/// what has been typed, and what to do once a hint is complete.
/// Points are in the detection's coordinates (global screen points in the app).
public final class HintSession {
    public enum Mode: Sendable { case click, copy }
    public enum ClickKind: Sendable { case left, right, double, hover }
    public enum Action: Equatable, Sendable {
        case click(CGPoint, ClickKind)
        case copy(String)
        /// Drag-select from one point to the other in the real app, then ⌘C.
        case selectInApp(from: CGPoint, to: CGPoint)
    }
    public enum Outcome: Equatable, Sendable { case ignored, redraw, cancel, act(Action) }

    public struct Target: Sendable {
        public enum Kind: Sendable { case word(Int), segment(Int), icon(Int) }
        public let kind: Kind
        public internal(set) var rect: CGRect
        public let screen: Int
        public var isText: Bool { if case .icon = kind { return false } else { return true } }
    }

    public private(set) var mode: Mode
    /// Click mode only: one hint per word instead of one per phrase.
    public private(set) var byWord = false
    public private(set) var detection: Detection?
    public private(set) var targets: [Target] = []
    public private(set) var codes: [String] = []
    public private(set) var typed = ""
    /// Copy mode: the word picked as the start of the selection.
    public private(set) var copyStart: Int?

    /// The screen whose targets get the shortest codes: where the active window is.
    public let focusScreen: Int

    // What has been read so far, per screen. Hints come from the quick pass until the full one is in.
    private let screenCount: Int
    private var quick: [Int: Detection] = [:]
    private var full: [Int: Detection] = [:]
    private var whole: Detection?
    /// Beginnings of codes kept free for targets that turn up later.
    private var free: [String] = []

    /// - Parameter screens: how many screens `add` will bring in.
    public init(mode: Mode, focusScreen: Int = 0, screens: Int = 1) {
        self.mode = mode
        self.focusScreen = focusScreen
        screenCount = screens
    }

    /// Everything at once, fully read.
    public func load(_ d: Detection) {
        whole = d
        rebuild()
    }

    /// One pass over one screen. Hints that are already up keep their codes: whoever is about to
    /// type one must not find it changed. What has no hint yet gets a code of its own.
    public func add(_ d: Detection, screen: Int, pass: Detector.Pass) {
        if pass == .full { full[screen] = d } else { quick[screen] = d }
        if mode == .copy {
            // Copying needs the full text; and with the first word picked, only its screen counts.
            guard pass == .full, copyStart == nil else { return }
        }
        guard let old = detection, !free.isEmpty else { rebuild(); return }
        let all = Detection.merged([old, d])
        detection = all
        let fresh = unhinted(list(all, words: old.words.count, segments: old.segments.count, icons: old.icons.count))
        targets += fresh
        codes += nextCodes(fresh.count, later: later)
    }

    /// Still waiting for a pass over some screen.
    public var isReading: Bool { whole == nil && full.count < screenCount }

    /// How many more times `add` can bring new targets.
    private var later: Int {
        guard whole == nil, copyStart == nil else { return 0 }
        return (0..<screenCount).reduce(0) { n, s in
            n + (full[s] != nil ? 0 : mode == .copy || quick[s] != nil ? 1 : 2)
        }
    }

    /// What a second reading found that has no hint yet. The two passes cut the same thing up
    /// differently, so go by where it is, not by what it says.
    private func unhinted(_ found: [Target]) -> [Target] {
        let up = targets
        return found.filter { new in
            let near = up.indices.filter { up[$0].screen == new.screen }
            // Clicking the old one would click the new one too.
            if near.contains(where: { Self.covers(new.rect, up[$0].rect) }) { return false }
            // A piece of a phrase that has its hint: a name in it, a badge, a bracket.
            guard let i = near.first(where: { up[$0].isText && Self.isPart(new, of: up[$0]) }) else { return true }
            // Unless the quick pass took an icon for the first letter ("○ Inbox" read as "O Inbox").
            // It may be a checkbox, so it gets a hint; the phrase's own moves on to where its text starts.
            guard !new.isText, let text = textAfterIcon(new.rect, in: up[i]) else { return false }
            targets[i].rect = text
            return true
        }
    }

    /// The rest of a phrase whose first "word" is one letter exactly where the icon is.
    private func textAfterIcon(_ icon: CGRect, in phrase: Target) -> CGRect? {
        guard case .segment(let s) = phrase.kind, let d = detection else { return nil }
        let words = d.segments[s].words.map { d.words[$0] }
        guard words.count > 1, words[0].text.count == 1,
              Self.covers(icon, words[0].rect), Self.covers(words[0].rect, icon) else { return nil }
        return words.dropFirst(2).reduce(words[1].rect) { $0.union($1.rect) }
    }

    private static func isPart(_ new: Target, of phrase: Target) -> Bool {
        // The full pass draws looser boxes around text than the quick one, so its middle has to do.
        new.isText ? covers(phrase.rect, new.rect) : phrase.rect.insetBy(dx: -slack, dy: -slack).contains(new.rect)
    }

    /// The passes' boxes for the same thing differ by a few points.
    private static let slack: CGFloat = 3
    private static func covers(_ a: CGRect, _ b: CGRect) -> Bool {
        a.insetBy(dx: -slack, dy: -slack).contains(CGPoint(x: b.midX, y: b.midY))
    }

    /// Indices of targets whose code still matches what has been typed.
    public var visible: [Int] { codes.indices.filter { codes[$0].hasPrefix(typed) } }

    public var help: String {
        if detection == nil || (targets.isEmpty && isReading) {
            return mode == .click ? "Reading the screen…" : "Reading the text…  ·  V back to clicking  ·  Esc"
        }
        if targets.isEmpty { return mode == .click ? "Nothing found to click  ·  V copy text  ·  Esc" : "No text found  ·  Esc" }
        switch mode {
        case .click:
            return "Type a hint to click  ·  ⇧ right-click  ·  ⌥ hover  ·  ⌘ double-click  ·  Tab \(byWord ? "phrases" : "single words")  ·  V copy text  ·  Esc"
        case .copy where copyStart == nil:
            return "Copy: type the hint on the first word  ·  V back to clicking  ·  Esc"
        case .copy:
            return "Now the last word  ·  ⏎ just this word  ·  ⇧ select it in the app instead  ·  ⌫ back  ·  Esc"
        }
    }

    public func press(_ k: KeyPress) -> Outcome {
        if k.special == .escape { return .cancel }
        if k.special == nil, k.char == "v" {
            mode = mode == .click ? .copy : .click
            copyStart = nil; rebuild()
            return .redraw
        }
        guard let d = detection else { return .ignored }

        switch k.special {
        case .backspace:
            if !typed.isEmpty { typed.removeLast(); return .redraw }
            if copyStart != nil { copyStart = nil; rebuild(); return .redraw }
            return .ignored
        case .tab:
            guard mode == .click else { return .ignored }
            byWord.toggle(); rebuild()
            return .redraw
        case .enter:
            guard mode == .copy, let s = copyStart, typed.isEmpty else { return .ignored }
            return .act(.copy(CopyText.text(from: s, to: s, in: d)))
        case .escape, .none:
            break
        }

        guard let c = k.char else { return .ignored }
        guard Hints.alphabet.contains(c) else { return .ignored }
        let next = typed + String(c)
        let matches = codes.indices.filter { codes[$0].hasPrefix(next) }
        guard !matches.isEmpty else { return .ignored }
        if matches.count == 1, codes[matches[0]] == next {
            typed = ""
            return choose(matches[0], k, d)
        }
        typed = next
        return .redraw
    }

    private func choose(_ i: Int, _ k: KeyPress, _ d: Detection) -> Outcome {
        let t = targets[i]
        switch mode {
        case .click:
            let kind: ClickKind = k.shift ? .right : k.option ? .hover : k.command ? .double : .left
            return .act(.click(CGPoint(x: t.rect.midX, y: t.rect.midY), kind))
        case .copy:
            guard case .word(let w) = t.kind else { return .ignored }
            // The first word picks the screen: only its words keep (now shorter) hints.
            guard let s = copyStart else { copyStart = w; relabel(); return .redraw }
            guard k.shift else { return .act(.copy(CopyText.text(from: s, to: w, in: d))) }
            let (a, b) = d.order(s) <= d.order(w) ? (d.words[s].rect, d.words[w].rect) : (d.words[w].rect, d.words[s].rect)
            return .act(.selectInApp(from: CGPoint(x: a.minX + 1, y: a.midY), to: CGPoint(x: b.maxX - 1, y: b.midY)))
        }
    }

    /// Starts over from the best reading of every screen.
    private func rebuild() {
        let order = [focusScreen] + (0..<screenCount).filter { $0 != focusScreen }
        let parts = order.compactMap { full[$0] ?? (mode == .click ? quick[$0] : nil) }
        detection = whole ?? (parts.isEmpty ? nil : .merged(parts))
        relabel()
    }

    /// New hints on what `detection` holds; its indices stay valid.
    private func relabel() {
        typed = ""; targets = []; codes = []; free = [""]
        guard let d = detection else { return }
        let all = list(d)
        // The first word picked decides the screen, else the focused one goes first.
        let first = copyStart.map { d.words[$0].screen } ?? focusScreen
        let here = all.filter { $0.screen == first }
        let elsewhere = copyStart == nil ? all.filter { $0.screen != first } : []
        targets = here + elsewhere
        codes = nextCodes(here.count, later: later + (elsewhere.isEmpty ? 0 : 1))
        codes += nextCodes(elsewhere.count, later: later)
    }

    /// What can be picked in this mode, in reading order, from the given indices on.
    private func list(_ d: Detection, words: Int = 0, segments: Int = 0, icons: Int = 0) -> [Target] {
        var out: [Target] = []
        if mode == .copy || byWord {
            out += (words..<d.words.count).map { Target(kind: .word($0), rect: d.words[$0].rect, screen: d.words[$0].screen) }
        } else {
            out += (segments..<d.segments.count).map { Target(kind: .segment($0), rect: d.segments[$0].rect, screen: d.segments[$0].screen) }
        }
        if mode == .click {
            out += (icons..<d.icons.count).map { Target(kind: .icon($0), rect: d.icons[$0].rect, screen: d.icons[$0].screen) }
        }
        return Detector.readingOrder(out.map(\.rect)).map { out[$0] }
    }

    /// Codes for the next batch of targets. Each batch gets its own beginning, and leaves some
    /// of its first letters unused for the `later` batches, so no code ever has to change.
    private func nextCodes(_ count: Int, later: Int) -> [String] {
        guard count > 0, !free.isEmpty else { return [] }
        let start = free.removeFirst()
        // Two at most from the first batch: every letter kept free there makes its codes longer.
        let keep = min(start.isEmpty ? 2 : 3, max(0, later - free.count))
        free += Hints.alphabet.suffix(keep).map { start + String($0) }
        return Hints.codes(count: count, first: Hints.alphabet.dropLast(keep)).map { start + $0 }
    }
}
