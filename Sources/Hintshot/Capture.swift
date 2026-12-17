import AppKit
import ScreenCaptureKit

enum Capture {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// Screenshots of the given displays, taken at the same time, at full pixel resolution,
    /// without Hintshot's own windows. Same order as `displays`.
    static func displays(_ displays: [(id: CGDirectDisplayID, scale: CGFloat)]) async throws -> [CGImage] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let jobs = try displays.map { want -> (SCContentFilter, SCStreamConfiguration) in
            guard let display = content.displays.first(where: { $0.displayID == want.id }) else {
                throw Failure(errorDescription: "display \(want.id) not found")
            }
            let config = SCStreamConfiguration()
            config.width = Int((CGFloat(display.width) * want.scale).rounded())
            config.height = Int((CGFloat(display.height) * want.scale).rounded())
            config.showsCursor = false
            config.captureResolution = .best
            return (SCContentFilter(display: display, excludingApplications: me, exceptingWindows: []), config)
        }
        return try await withThrowingTaskGroup(of: (Int, CGImage).self) { group in
            for (i, job) in jobs.enumerated() {
                group.addTask { (i, try await SCScreenshotManager.captureImage(contentFilter: job.0, configuration: job.1)) }
            }
            var images = [CGImage?](repeating: nil, count: jobs.count)
            for try await (i, image) in group { images[i] = image }
            return images.map { $0! }
        }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
