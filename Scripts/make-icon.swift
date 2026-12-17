// Draws the 1024px app icon: a dark screen with Vimium-yellow hint labels.
import AppKit

let out = CommandLine.arguments[1]
let S: CGFloat = 1024
let img = NSImage(size: NSSize(width: S, height: S))
img.lockFocus()
let bg = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
NSGradient(starting: NSColor(srgbRed: 0.16, green: 0.17, blue: 0.21, alpha: 1),
           ending: NSColor(srgbRed: 0.07, green: 0.07, blue: 0.09, alpha: 1))!.draw(in: bg, angle: -90)
// Faint "text lines" a screenshot would hold.
NSColor.white.withAlphaComponent(0.16).setFill()
for (y, w) in [(640.0, 520.0), (540.0, 440.0), (440.0, 560.0), (340.0, 380.0)] {
    NSBezierPath(roundedRect: NSRect(x: 230, y: y, width: w, height: 34), xRadius: 17, yRadius: 17).fill()
}
func label(_ text: String, at p: NSPoint, size: CGFloat) {
    let font = NSFont.monospacedSystemFont(ofSize: size, weight: .heavy)
    let str = NSAttributedString(string: text, attributes: [.font: font,
        .foregroundColor: NSColor(srgbRed: 0.19, green: 0.15, blue: 0.02, alpha: 1)])
    let s = str.size()
    let r = NSRect(x: p.x, y: p.y, width: s.width + size * 0.5, height: s.height + size * 0.12)
    let path = NSBezierPath(roundedRect: r, xRadius: size * 0.22, yRadius: size * 0.22)
    NSGradient(starting: NSColor(srgbRed: 1, green: 0.97, blue: 0.52, alpha: 1),
               ending: NSColor(srgbRed: 1, green: 0.77, blue: 0.26, alpha: 1))!.draw(in: path, angle: 90)
    NSColor(srgbRed: 0.89, green: 0.75, blue: 0.14, alpha: 1).setStroke()
    path.lineWidth = size * 0.06; path.stroke()
    str.draw(at: NSPoint(x: r.minX + size * 0.25, y: r.minY + size * 0.06))
}
label("SA", at: NSPoint(x: 190, y: 600), size: 120)
label("F", at: NSPoint(x: 560, y: 380), size: 190)
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
