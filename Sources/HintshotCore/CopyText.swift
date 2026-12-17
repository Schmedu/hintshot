import CoreGraphics
import Foundation

public enum CopyText {
    /// The text from word `a` to word `b` (either order), as it reads on screen.
    ///
    /// Lines in between only count when they overlap the column the two words span,
    /// so copying inside one card of a multi-column layout skips the cards beside it.
    /// Ends are widened to whitespace so "$47/monthly" or "pay." stay whole.
    public static func text(from a: Int, to b: Int, in d: Detection) -> String {
        var (s, e) = (a, b)
        if d.order(s) > d.order(e) { swap(&s, &e) }
        let ws = d.words[s], we = d.words[e]
        let la = d.lines[ws.line], lb = d.lines[we.line]

        if ws.line == we.line {
            return slice(la.text, from: ws.range.location, to: NSMaxRange(we.range))
        }
        let spanMin = min(la.rect.minX, lb.rect.minX), spanMax = max(la.rect.maxX, lb.rect.maxX)
        var parts: [(text: String, rect: CGRect)] = []
        parts.append((slice(la.text, from: ws.range.location, to: (la.text as NSString).length), la.rect))
        if we.line > ws.line + 1 {
            for i in (ws.line + 1)..<we.line {
                let l = d.lines[i]
                guard l.rect.maxX > spanMin, l.rect.minX < spanMax else { continue }
                parts.append((l.text, l.rect))
            }
        }
        parts.append((slice(lb.text, from: 0, to: NSMaxRange(we.range)), lb.rect))

        var out = parts[0].text
        for i in 1..<parts.count {
            out += Detector.sameRow(parts[i - 1].rect, parts[i].rect) ? " " : "\n"
            out += parts[i].text
        }
        return out
    }

    /// `text[from..<to]`, widened outwards to the nearest whitespace.
    static func slice(_ text: String, from: Int, to: Int) -> String {
        let ns = text as NSString
        let space = CharacterSet.whitespacesAndNewlines
        func isSpace(_ i: Int) -> Bool {
            guard let u = UnicodeScalar(ns.character(at: i)) else { return false }
            return space.contains(u)
        }
        var lo = max(0, min(from, ns.length)), hi = max(lo, min(to, ns.length))
        while lo > 0, !isSpace(lo - 1) { lo -= 1 }
        while hi < ns.length, !isSpace(hi) { hi += 1 }
        return ns.substring(with: NSRange(location: lo, length: hi - lo))
            .trimmingCharacters(in: space)
    }
}
