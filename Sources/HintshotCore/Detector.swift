import CoreGraphics
import Foundation
import Vision

// Rects are in screenshot pixels (origin top-left) straight out of `Detector.detect`,
// and in global screen points once `placed(at:pointsPerPixel:screen:)` has moved them.

/// One recognised word.
public struct Word: Sendable {
    public let text: String
    public internal(set) var rect: CGRect
    /// Index into `Detection.lines`.
    public internal(set) var line: Int
    /// UTF-16 range of the word inside its line's text.
    public let range: NSRange
    public internal(set) var screen = 0
}

/// One run of text as the OCR saw it; lines are stored in reading order.
public struct Line: Sendable {
    public let text: String
    public internal(set) var rect: CGRect
    public internal(set) var words: [Int] = []
    public internal(set) var screen = 0
}

/// Words of one line with no wide gap between them: a button label, a menu item, a link.
public struct Segment: Sendable {
    public internal(set) var rect: CGRect
    public internal(set) var words: [Int]
    public internal(set) var screen = 0
}

public struct Icon: Sendable {
    public internal(set) var rect: CGRect
    public internal(set) var screen = 0
}

public struct Detection: Sendable {
    public var lines: [Line] = []
    public var words: [Word] = []
    public var segments: [Segment] = []
    public var icons: [Icon] = []
    public var size: CGSize = .zero
    public init() {}

    /// Position of a word in reading order, for comparing two words.
    func order(_ w: Int) -> (Int, Int) { (words[w].line, words[w].range.location) }

    /// Moves a detection from screenshot pixels to global points: `origin + pixels × pointsPerPixel`.
    public func placed(at origin: CGPoint, pointsPerPixel k: CGFloat, screen: Int) -> Detection {
        func m(_ r: CGRect) -> CGRect {
            CGRect(x: origin.x + r.minX * k, y: origin.y + r.minY * k, width: r.width * k, height: r.height * k)
        }
        var d = self
        for i in d.lines.indices { d.lines[i].rect = m(d.lines[i].rect); d.lines[i].screen = screen }
        for i in d.words.indices { d.words[i].rect = m(d.words[i].rect); d.words[i].screen = screen }
        for i in d.segments.indices { d.segments[i].rect = m(d.segments[i].rect); d.segments[i].screen = screen }
        for i in d.icons.indices { d.icons[i].rect = m(d.icons[i].rect); d.icons[i].screen = screen }
        d.size = CGSize(width: size.width * k, height: size.height * k)
        return d
    }

    /// One detection out of several screens' detections, indices renumbered.
    public static func merged(_ parts: [Detection]) -> Detection {
        var out = Detection()
        for p in parts {
            let lineBase = out.lines.count, wordBase = out.words.count
            for var l in p.lines { l.words = l.words.map { $0 + wordBase }; out.lines.append(l) }
            for var w in p.words { w.line += lineBase; out.words.append(w) }
            for var s in p.segments { s.words = s.words.map { $0 + wordBase }; out.segments.append(s) }
            out.icons += p.icons
        }
        return out
    }
}

public enum Detector {
    /// `quick` finds where the text is in about 70 ms but misreads letters: enough to click.
    /// `full` reads it properly, five times slower at best: needed to copy.
    public enum Pass: Sendable { case quick, full }

    /// - Parameters:
    ///   - image: the screenshot.
    ///   - scale: pixels per point (2 on Retina); icon sizes are judged in points.
    public static func detect(_ image: CGImage, scale: CGFloat = 2, pass: Pass = .full) throws -> Detection {
        try detect(image, scale: scale, request: textRequest(pass)) { EdgeMap(image) }
    }

    /// `edges` is only asked for once the text is read, so it can be worked out meanwhile.
    static func detect(_ image: CGImage, scale: CGFloat, request: VNRecognizeTextRequest,
                       edges: () -> EdgeMap?) throws -> Detection {
        var d = Detection()
        d.size = CGSize(width: image.width, height: image.height)
        try recognizeText(image, request, into: &d)
        buildSegments(&d, tightBoxes: request.recognitionLevel == .fast)
        if let edges = edges() {
            d.icons = findIcons(edges, words: d.words, scale: scale)
                .filter { !isPunctuation($0, in: d, scale: scale) }
                .map { Icon(rect: $0) }
        }
        return d
    }

    static func textRequest(_ pass: Pass) -> VNRecognizeTextRequest {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = pass == .quick ? .fast : .accurate
        req.usesLanguageCorrection = false
        req.automaticallyDetectsLanguage = pass == .full
        return req
    }

    // MARK: Text

    private static func recognizeText(_ image: CGImage, _ req: VNRecognizeTextRequest, into d: inout Detection) throws {
        let W = CGFloat(image.width), H = CGFloat(image.height)
        func pixels(_ r: CGRect) -> CGRect {   // Vision: normalised, origin bottom-left
            CGRect(x: r.minX * W, y: (1 - r.maxY) * H, width: r.width * W, height: r.height * H)
        }
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([req])

        var raw: [(text: String, rect: CGRect, words: [(String, CGRect, NSRange)])] = []
        for obs in req.results ?? [] {
            guard let cand = obs.topCandidates(1).first else { continue }
            let s = cand.string
            var ws: [(String, CGRect, NSRange)] = []
            s.enumerateSubstrings(in: s.startIndex..., options: .byWords) { w, r, _, _ in
                guard let w, let box = try? cand.boundingBox(for: r) else { return }
                let rect = pixels(box.boundingBox)
                guard rect.width > 1, rect.height > 1 else { return }
                ws.append((w, rect, NSRange(r, in: s)))
            }
            var text = s
            // A ✓ before a list item comes out of OCR as "V": drop it, the icon pass finds the ✓.
            // (Vision's word boxes are too loose to judge the gap, so go by the letters.)
            if ws.count >= 2, ["V", "v", "Y", "y"].contains(ws[0].0),
               let next = ws[1].0.first, next.isUppercase || next.isNumber {
                let cut = ws[1].2.location
                text = (s as NSString).substring(from: cut)
                ws = ws.dropFirst().map { ($0.0, $0.1, NSRange(location: $0.2.location - cut, length: $0.2.length)) }
            }
            guard !ws.isEmpty else { continue }
            let rect = ws.dropFirst().reduce(ws[0].1) { $0.union($1.1) }
            raw.append((text, rect, ws))
        }
        for i in readingOrder(raw.map(\.rect)) {
            let lineIndex = d.lines.count
            var line = Line(text: raw[i].text, rect: raw[i].rect)
            for (text, rect, range) in raw[i].words {
                line.words.append(d.words.count)
                d.words.append(Word(text: text, rect: rect, line: lineIndex, range: range))
            }
            d.lines.append(line)
        }
    }

    /// Two rects sit on the same visual row when their centres are within half a line height.
    public static func sameRow(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.midY - b.midY) < 0.5 * min(a.height, b.height)
    }

    /// Indices sorted top-to-bottom by row, left-to-right within a row.
    static func readingOrder(_ rects: [CGRect]) -> [Int] {
        let byY = rects.indices.sorted { rects[$0].midY < rects[$1].midY }
        var rows: [[Int]] = []
        for i in byY {
            if let first = rows.last?.first, sameRow(rects[first], rects[i]) {
                rows[rows.count - 1].append(i)
            } else {
                rows.append([i])
            }
        }
        return rows.flatMap { $0.sorted { rects[$0].minX < rects[$1].minX } }
    }

    /// - Parameter tightBoxes: the quick pass draws its boxes close around the letters, so an
    ///   ordinary space measures up to 0.9 of the line's height (non-Retina); the full pass's
    ///   boxes nearly touch.
    private static func buildSegments(_ d: inout Detection, tightBoxes: Bool) {
        /// Punctuation between two words belongs to neither box and widens the gap.
        func marks(_ a: Int, _ b: Int, _ text: String) -> Int {
            let from = NSMaxRange(d.words[a].range), to = d.words[b].range.location
            guard from < to else { return 0 }
            return (text as NSString).substring(with: NSRange(location: from, length: to - from)).filter { !$0.isWhitespace }.count
        }
        for line in d.lines {
            let ids = line.words.sorted { d.words[$0].rect.minX < d.words[$1].rect.minX }
            var run: [Int] = []
            func flush() {
                guard !run.isEmpty else { return }
                let rect = run.dropFirst().reduce(d.words[run[0]].rect) { $0.union(d.words[$1].rect) }
                d.segments.append(Segment(rect: rect, words: run))
                run = []
            }
            for id in ids {
                if let last = run.last {
                    let gap = d.words[id].rect.minX - d.words[last].rect.maxX
                    let space = tightBoxes ? (1.1 + 0.6 * CGFloat(marks(last, id, line.text))) * line.rect.height
                                           : 0.8 * d.words[last].rect.height
                    if gap > space { flush() }
                }
                run.append(id)
            }
            flush()
        }
    }

    // MARK: Icons

    /// Where a screenshot has sharp edges. The same for both passes, so it's worked out once.
    struct EdgeMap: Sendable {
        let width: Int, height: Int
        let edge: [UInt8]   // row 0 = top of the image

        init?(_ image: CGImage) {
            guard let edge = Detector.edges(image) else { return nil }
            (width, height, self.edge) = (image.width, image.height, edge)
        }
    }

    private static func edges(_ image: CGImage) -> [UInt8]? {
        let W = image.width, H = image.height
        var px = [UInt8](repeating: 0, count: W * H * 4)
        let drawn = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: W, height: H, bitsPerComponent: 8,
                                      bytesPerRow: W * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: W, height: H))
            return true
        }
        guard drawn else { return nil }

        // Luminance, then an edge mask.
        var lum = [Int16](repeating: 0, count: W * H)
        for i in 0..<(W * H) {
            lum[i] = Int16((Int(px[i * 4]) * 3 + Int(px[i * 4 + 1]) * 6 + Int(px[i * 4 + 2])) / 10)
        }
        var edge = [UInt8](repeating: 0, count: W * H)
        for r in 0..<(H - 1) {
            let row = r * W
            for x in 0..<(W - 1) {
                let l = lum[row + x]
                if abs(l - lum[row + x + 1]) > 35 || abs(l - lum[row + W + x]) > 35 { edge[row + x] = 1 }
            }
        }
        return edge
    }

    /// Whether a blob is a sign the word boxes leave out: between the words of a phrase (/ : &), or
    /// stuck to its first or last word (@name). It clicks the phrase, which has its own hint.
    private static func isPunctuation(_ icon: CGRect, in d: Detection, scale: CGFloat) -> Bool {
        let near = 3 * scale
        return d.segments.contains { phrase in
            if phrase.rect.insetBy(dx: -near, dy: -near).contains(icon) { return true }
            guard sameRow(phrase.rect, icon), icon.height < 1.5 * phrase.rect.height,
                  let first = phrase.words.first, let last = phrase.words.last else { return false }
            let text = d.lines[d.words[first].line].text as NSString
            func sign(at i: Int) -> Bool {
                guard i >= 0, i < text.length, let c = text.substring(with: NSRange(location: i, length: 1)).first else { return false }
                return c.isASCII && !c.isWhitespace && !c.isLetter && !c.isNumber
            }
            return abs(phrase.rect.minX - icon.maxX) < near && sign(at: d.words[first].range.location - 1)
                || abs(icon.minX - phrase.rect.maxX) < near && sign(at: NSMaxRange(d.words[last].range))
        }
    }

    /// Small blobs of sharp edges that aren't text: toolbar icons, chevrons, checkboxes.
    static func findIcons(_ map: EdgeMap, words: [Word], scale: CGFloat) -> [CGRect] {
        let W = map.width, H = map.height
        var edge = map.edge
        // Text is handled by OCR: blank it out.
        for w in words {
            let x0 = max(0, Int(w.rect.minX) - 3), x1 = min(W - 1, Int(w.rect.maxX) + 3)
            let r0 = max(0, Int(w.rect.minY) - 3), r1 = min(H - 1, Int(w.rect.maxY) + 3)
            guard x0 < x1, r0 < r1 else { continue }
            for r in r0...r1 { for x in x0...x1 { edge[r * W + x] = 0 } }
        }
        // Dilate so the strokes of one icon merge into one blob.
        let D = max(1, Int((1.5 * scale).rounded()))
        var blob = [UInt8](repeating: 0, count: W * H)
        for r in 0..<H {
            for x in 0..<W where edge[r * W + x] == 1 {
                for rr in max(0, r - D)...min(H - 1, r + D) {
                    let row = rr * W
                    for xx in max(0, x - D)...min(W - 1, x + D) { blob[row + xx] = 1 }
                }
            }
        }
        // Connected components.
        let minSide = Int(9 * scale), maxSide = Int(56 * scale)
        var found: [CGRect] = []
        var stack: [Int] = []
        for start in 0..<(W * H) where blob[start] == 1 {
            var minX = W, maxX = 0, minR = H, maxR = 0
            blob[start] = 2
            stack.append(start)
            while let p = stack.popLast() {
                let x = p % W, r = p / W
                if x < minX { minX = x }; if x > maxX { maxX = x }
                if r < minR { minR = r }; if r > maxR { maxR = r }
                if x + 1 < W, blob[p + 1] == 1 { blob[p + 1] = 2; stack.append(p + 1) }
                if x > 0, blob[p - 1] == 1 { blob[p - 1] = 2; stack.append(p - 1) }
                if r + 1 < H, blob[p + W] == 1 { blob[p + W] = 2; stack.append(p + W) }
                if r > 0, blob[p - W] == 1 { blob[p - W] = 2; stack.append(p - W) }
            }
            let w = maxX - minX + 1, h = maxR - minR + 1
            let aspect = Double(w) / Double(h)
            guard w >= minSide, h >= minSide, w <= maxSide, h <= maxSide,
                  aspect > 0.4, aspect < 2.5,
                  minX > 1, minR > 1, maxX < W - 2, maxR < H - 2   // screen corners, window edges
            else { continue }
            // Shrink back by the dilation so the box hugs the icon.
            found.append(CGRect(x: minX + D, y: minR + D, width: max(1, w - 2 * D), height: max(1, h - 2 * D)))
        }
        // Drop blobs that are mostly leftover text, and blobs inside another blob.
        let wordRects = words.map { $0.rect.insetBy(dx: -2, dy: -2) }
        found = found.filter { icon in
            let area = icon.width * icon.height
            return !wordRects.contains { w in
                let i = w.intersection(icon)
                return !i.isNull && i.width * i.height > 0.2 * area
            }
        }
        return found.filter { icon in !found.contains { $0 != icon && $0.contains(icon) } }
    }
}
