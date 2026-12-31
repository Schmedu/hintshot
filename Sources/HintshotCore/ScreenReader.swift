import CoreGraphics
import Foundation
import Vision

/// Reads several screens in the order their hints matter: first a quick pass over every screen
/// (the focused one first), then the full pass in the same order.
///
/// One after the other on purpose: Vision queues the requests of one process anyway, and in
/// parallel the focused screen could end up last in that queue.
public final class ScreenReader: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var current: VNRequest?

    public init() {}

    /// Stops reading, also in the middle of a pass; `found` isn't called any more. A full pass
    /// that nobody waits for would hold up the next one.
    public func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
        current?.cancel()
    }

    private func begin(_ request: VNRequest) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled else { return false }
        current = request
        return true
    }

    private var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    /// Calls `found` from a background queue, twice per screen. A pass that fails finds nothing.
    /// - Parameter first: the screen to read first.
    public func read(_ screens: [(image: CGImage, scale: CGFloat)], first: Int,
                     found: @escaping @Sendable (_ screen: Int, _ pass: Detector.Pass, _ detection: Detection) -> Void) {
        let order = [first] + screens.indices.filter { $0 != first }
        let edges = screens.map { Later(image: $0.image) }
        let queue = DispatchQueue.global(qos: .userInteractive)
        for i in order { queue.async { edges[i].work() } }
        @Sendable func run(_ pass: Detector.Pass) {
            for i in order {
                let request = Detector.textRequest(pass)
                guard self.begin(request) else { return }
                let d = try? Detector.detect(screens[i].image, scale: screens[i].scale, request: request) { edges[i].value }
                guard !self.isCancelled else { return }
                found(i, pass, d ?? Detection())
            }
        }
        queue.async {
            run(.quick)
            // Nobody is looking at the clock any more: leave the fast lane to the drawing.
            DispatchQueue.global(qos: .userInitiated).async { run(.full) }
        }
    }

    /// Loads the text recognition, so the first hints don't have to wait for it.
    public static func warmUp() {
        DispatchQueue.global(qos: .utility).async {
            guard let blank = CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage() else { return }
            for pass in [Detector.Pass.quick, .full] { _ = try? Detector.detect(blank, pass: pass) }
        }
    }

    /// An edge map being worked out on another thread; `value` waits for it.
    private final class Later: @unchecked Sendable {
        private let image: CGImage
        private let done = DispatchGroup()
        private var map: Detector.EdgeMap?
        init(image: CGImage) { self.image = image; done.enter() }
        func work() { map = Detector.EdgeMap(image); done.leave() }
        var value: Detector.EdgeMap? { done.wait(); return map }
    }
}
