import AppKit
import GridCore
import Observation
import ScreenCaptureKit

/// Only this controller requests permission, and only from an explicit user action.
/// Renderers, tests and the organizer sandbox never consult the user's permission or preference.
@MainActor @Observable final class PreviewPreferences {
    private let defaults: UserDefaults?
    private let access: () -> Bool
    private let request: () -> Bool
    private static let key = "overview.windowPreviews"
    private(set) var enabled: Bool
    private(set) var authorized = false
    var active: Bool { enabled && authorized }

    init(defaults: UserDefaults?, access: @escaping () -> Bool = CGPreflightScreenCaptureAccess,
         request: @escaping () -> Bool = CGRequestScreenCaptureAccess) {
        self.defaults = defaults
        self.access = access
        self.request = request
        enabled = defaults?.bool(forKey: Self.key) ?? false
    }

    func refresh() {
        authorized = enabled && access()
    }

    func setEnabled(_ value: Bool) {
        guard let defaults else { return }
        enabled = value
        defaults.set(value, forKey: Self.key)
        refresh()
        if value && !authorized { authorized = request() }
    }

    func openPrivacySettings() {
        guard defaults != nil else { return }
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }
}

/// A single discovery per batch, including windows parked beyond the screen edges.
/// Never substitute a display capture, a title match, or a different owner.
enum WindowCapture {
    static func pixelSize(_ size: CGSize, limit: Int) -> CGSize? {
        let largest = max(size.width, size.height)
        guard size.width.isFinite, size.height.isFinite, min(size.width, size.height) >= 1, limit > 0 else { return nil }
        let scale = min(2, CGFloat(limit) / largest)
        return CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
    }

    static func matches(_ identity: WindowIdentity, id: CGWindowID, pid: pid_t?) -> Bool {
        identity.id != 0 && identity.id == id && identity.pid > 0 && identity.pid == pid
    }

    static func image(_ window: SCWindow, limit: Int) async throws -> CGImage? {
        guard let size = pixelSize(window.frame.size, limit: limit) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.width = Int(size.width)
        config.height = Int(size.height)
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.capturesAudio = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    static func discover() async throws -> PreviewSession.Snapshot {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        let windows = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        return { identity, limit in
            guard let window = windows[identity.id], identity.pid != ProcessInfo.processInfo.processIdentifier,
                  matches(identity, id: window.windowID, pid: window.owningApplication?.processID) else { return nil }
            return try? await image(window, limit: limit)
        }
    }
}

/// One instance per visible panel. Serial snapshots bound outstanding work, and a
/// late result from an older request cannot repopulate a closed panel.
@MainActor @Observable final class PreviewSession {
    typealias Snapshot = (WindowIdentity, Int) async -> CGImage?
    typealias Discover = () async throws -> Snapshot
    static let capacity = 48
    private var generation = 0
    private(set) var images = [WindowIdentity: CGImage]()
    private(set) var loading = false
    private(set) var unavailable = false

    func clear() {
        generation += 1
        images.removeAll()
        loading = false
        unavailable = false
    }

    func load(_ identities: [WindowIdentity], enlarged: Bool, permission: PreviewPreferences,
              discover: Discover = WindowCapture.discover) async {
        guard !Task.isCancelled else { return }
        clear()
        let token = generation
        guard permission.active, !identities.isEmpty else { return }
        loading = true
        defer { if token == generation { loading = false } }
        // Ignore flicks and intermediate results while typing.
        try? await Task.sleep(for: .milliseconds(90))
        guard !Task.isCancelled, token == generation, permission.active else { return }
        permission.refresh()
        guard permission.active else { return }
        do {
            let capture = try await discover()
            var seen = Set<WindowIdentity>()
            for identity in identities.prefix(enlarged ? 1 : Self.capacity) where seen.insert(identity).inserted {
                guard !Task.isCancelled, token == generation, permission.active else { return }
                let image = await capture(identity, enlarged ? 960 : 512)
                guard !Task.isCancelled, token == generation, permission.active else { return }
                if let image { images[identity] = image }
            }
            guard !Task.isCancelled, token == generation else { return }
            permission.refresh()
            if !permission.active { clear(); return }
            unavailable = images.isEmpty
        } catch {
            if token == generation && !Task.isCancelled {
                permission.refresh()
                unavailable = true
            }
        }
    }
}
