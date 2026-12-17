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
        public let rect: CGRect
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

    public init(mode: Mode, focusScreen: Int = 0) {
        self.mode = mode
        self.focusScreen = focusScreen
    }

    public func load(_ d: Detection) {
        detection = d
        rebuild()
    }

    /// Indices of targets whose code still matches what has been typed.
    public var visible: [Int] { codes.indices.filter { codes[$0].hasPrefix(typed) } }

    public var help: String {
        guard detection != nil else { return "Reading the screen…" }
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
        if c == "v" {
            mode = mode == .click ? .copy : .click
            copyStart = nil; rebuild()
            return .redraw
        }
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
            guard let s = copyStart else { copyStart = w; rebuild(); return .redraw }
            guard k.shift else { return .act(.copy(CopyText.text(from: s, to: w, in: d))) }
            let (a, b) = d.order(s) <= d.order(w) ? (d.words[s].rect, d.words[w].rect) : (d.words[w].rect, d.words[s].rect)
            return .act(.selectInApp(from: CGPoint(x: a.minX + 1, y: a.midY), to: CGPoint(x: b.maxX - 1, y: b.midY)))
        }
    }

    private func rebuild() {
        typed = ""
        guard let d = detection else { targets = []; codes = []; return }
        let words = d.words.indices.map { Target(kind: .word($0), rect: d.words[$0].rect, screen: d.words[$0].screen) }
        var list: [Target]
        switch mode {
        case .copy:
            let screen = copyStart.map { d.words[$0].screen }
            list = words.filter { screen == nil || $0.screen == screen }
        case .click:
            list = byWord
                ? words
                : d.segments.indices.map { Target(kind: .segment($0), rect: d.segments[$0].rect, screen: d.segments[$0].screen) }
            list += d.icons.indices.map { Target(kind: .icon($0), rect: d.icons[$0].rect, screen: d.icons[$0].screen) }
        }
        let ordered = Detector.readingOrder(list.map(\.rect)).map { list[$0] }
        targets = ordered.filter { $0.screen == focusScreen } + ordered.filter { $0.screen != focusScreen }
        var c = Hints.codes(count: targets.count)
        if Set(targets.map(\.screen)).count > 1 {
            // Shortest codes first, so the focused screen (listed first) gets them.
            c = c.enumerated().sorted { ($0.element.count, $0.offset) < ($1.element.count, $1.offset) }.map(\.element)
        }
        codes = c
    }
}
