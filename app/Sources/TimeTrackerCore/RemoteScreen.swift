import AppKit
import ScreenCaptureKit
import Vision

/// Reads what's in front on a Mac you're controlling through Jump Desktop: a snapshot of just the Jump
/// Desktop window, read with Apple's on-device text recognition and thrown away straight after. Only the
/// top of the remote screen is kept: the front app's name (from its menu bar) and window titles near the
/// top. Nothing else is stored, and nothing leaves this Mac except as part of the activity Claude reads.
public enum RemoteScreen {
    public static let jumpBundles: Set<String> = ["com.p5sys.jump.mac.viewer", "com.p5sys.jump.mac.viewer.web"]

    public static func isJump(bundle: String, app: String) -> Bool {
        jumpBundles.contains(bundle) || app == "Jump Desktop"
    }

    public static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }
    public static func requestPermission() { _ = CGRequestScreenCaptureAccess() }

    public struct Reading {
        public var app: String       // the remote Mac's front app, e.g. "Premiere Pro"
        public var text: String      // window titles near the top, up to 300 characters
    }

    /// Snapshot and read the largest on-screen window of the given app. Nil without permission or on failure.
    public static func read(bundle: String, machineName: String) async -> Reading? {
        guard hasPermission else { return nil }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let candidates = content.windows
                .filter({ $0.owningApplication?.bundleIdentifier == bundle && $0.frame.width > 400 && $0.frame.height > 300 })
            // The window you're in (its title is the machine's name); else the largest.
            guard let window = candidates.first(where: { $0.title == machineName })
                    ?? candidates.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })
            else { return nil }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let config = SCStreamConfiguration()
            config.width = Int(window.frame.width)
            config.height = Int(window.frame.height)
            config.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return recognize(image, ignoring: [machineName, window.title ?? ""])
        } catch {
            return nil
        }
    }

    /// Text recognition on the snapshot; keeps only the remote menu bar and the band of titles below it.
    static func recognize(_ image: CGImage, ignoring: [String]) -> Reading? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: image).perform([request])
        let ignore = Set(ignoring.map { $0.lowercased() }.filter { !$0.isEmpty })
        // Vision's boxes are normalised with the origin at the bottom left.
        let lines = (request.results ?? []).compactMap { obs -> (text: String, x: Double, y: Double)? in
            guard let t = obs.topCandidates(1).first?.string.trimmingCharacters(in: .whitespaces), t.count > 1,
                  !ignore.contains(t.lowercased()) else { return nil }
            return (t, Double(obs.boundingBox.minX), Double(obs.boundingBox.midY))
        }
        guard let top = lines.map(\.y).max() else { return nil }
        // The remote menu bar is the highest row of text; its leftmost item is the front app's name.
        let menuRow = lines.filter { top - $0.y < 0.015 }.sorted { $0.x < $1.x }
        let app = menuRow.first?.text ?? ""
        // Window titles sit in the band just below it.
        let band = lines.filter { top - $0.y >= 0.015 && top - $0.y < 0.15 }.sorted { $0.y > $1.y }
        var text = ""
        for line in band where !text.contains(line.text) {
            if text.count + line.text.count > 300 { break }
            text += (text.isEmpty ? "" : " · ") + line.text
        }
        return app.isEmpty && text.isEmpty ? nil : Reading(app: app, text: text)
    }
}
