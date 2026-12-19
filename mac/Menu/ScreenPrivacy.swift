import AppKit
import ScreenCaptureKit

/// With exclusions, admit identified processes only. A blocked app that
/// launches or relaunches after capture starts must never get a first frame.
struct ScreenPrivacy: Equatable {
    static let key = "live.screen.excludedApps"
    static let environmentKey = "SCUBADIVE_EXCLUDED_APPS"
    let apps: [String: String]

    static var current: Self {
        guard let value = UserDefaults.standard.object(forKey: key) else { return Self(apps: [:]) }
        // A corrupt preference must not silently enable full-display capture.
        return Self(apps: value as? [String: String] ?? ["": "Invalid filter. Remove and add apps again."])
    }

    func blocked(_ identifier: String?) -> Bool {
        guard !apps.isEmpty else { return false }
        guard let id = identifier?.lowercased(), !id.isEmpty else { return true }
        return apps.keys.contains {
            let prefix = $0.lowercased()
            return prefix.isEmpty || id == prefix || id.hasPrefix(prefix + ".")
        }
    }

    enum Failure: Error { case noShareableApps }

    @MainActor func filter(_ content: SCShareableContent, display: SCDisplay,
                           excluding pid: pid_t) throws -> SCContentFilter {
        let own = content.applications.filter { $0.processID == pid }
        if apps.isEmpty && !own.isEmpty {
            return SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        }
        let included = content.applications.filter { app in
            guard app.processID != pid, !blocked(app.bundleIdentifier) else { return false }
            if apps.isEmpty { return true }
            guard let process = NSRunningApplication(processIdentifier: app.processID),
                  let identifier = process.bundleIdentifier, identifier == app.bundleIdentifier,
                  !blocked(identifier) else { return false }
            // Some embedded helpers have unrelated bundle identifiers.
            if let url = process.bundleURL {
                for part in url.pathComponents.indices where url.pathComponents[part].hasSuffix(".app") {
                    let path = NSString.path(withComponents: Array(url.pathComponents[...part]))
                    if let owner = Bundle(path: path)?.bundleIdentifier, blocked(owner) { return false }
                }
            }
            return true
        }
        guard !included.isEmpty else { throw Failure.noShareableApps }
        return SCContentFilter(display: display, including: included, exceptingWindows: [])
    }
}
