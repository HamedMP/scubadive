import AppKit
import ScreenCaptureKit

@available(macOS 14.0, *)
@main struct Screen {
    static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "--request-access" {
            exit(CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() ? 0 : 1)
        }
        guard CGPreflightScreenCaptureAccess() else { exit(1) }
        let initialID = CGMainDisplayID()
        let raw = ProcessInfo.processInfo.environment[ScreenPrivacy.environmentKey] ?? "{}"
        let privacy = ScreenPrivacy(apps: try JSONDecoder().decode([String:String].self, from: Data(raw.utf8)))
        var filter: SCContentFilter?
        let config = SCStreamConfiguration()
        config.showsCursor = true
        // No capture before the host receives an authenticated frame request.
        while let command = await Task.detached(operation: { readLine() }).value {
            guard command == "frame", CGMainDisplayID() == initialID,
                  CGDisplayIsActive(initialID) != 0, CGPreflightScreenCaptureAccess() else { break }
            if filter == nil || !privacy.apps.isEmpty {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                guard let display = content.displays.first(where: { $0.displayID == initialID }) else { break }
                filter = privacy.apps.isEmpty ? SCContentFilter(display: display, excludingWindows: [])
                    : try privacy.filter(content, display: display, excluding: getpid())
                config.width = min(1280, display.width)
                config.height = config.width * display.height / display.width
            }
            guard let filter else { break }
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            guard let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.65]),
                  jpeg.count <= 2097152 else { break }
            var count = UInt32(jpeg.count).bigEndian
            let output = FileHandle.standardOutput
            try output.write(contentsOf: withUnsafeBytes(of: &count) { Data($0) })
            try output.write(contentsOf: jpeg)
        }
    }
}
