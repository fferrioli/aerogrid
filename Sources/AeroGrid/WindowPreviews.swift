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
    private static let reuseKey = "overview.reuseThumbnails"
    let cache = ThumbnailCache()
    var reuseThumbnails: Bool {
        didSet {
            defaults?.set(reuseThumbnails, forKey: Self.reuseKey)
            if !reuseThumbnails { cache.clear() }
        }
    }
    private(set) var enabled: Bool
    private(set) var authorized = false
    var active: Bool { enabled && authorized }

    init(defaults: UserDefaults?, access: @escaping () -> Bool = CGPreflightScreenCaptureAccess,
         request: @escaping () -> Bool = CGRequestScreenCaptureAccess) {
        self.defaults = defaults
        self.access = access
        self.request = request
        reuseThumbnails = defaults?.object(forKey: Self.reuseKey) as? Bool ?? true
        enabled = defaults?.bool(forKey: Self.key) ?? false
    }

    func refresh() {
        authorized = enabled && access()
        if !active { cache.clear() }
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
        config.ignoreGlobalClipSingleWindow = true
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

/// Shares small thumbnails across the gesture HUD and the map. Expiry keeps
/// running after the last panel closes. Search images never enter the cache.
@MainActor final class ThumbnailCache {
    struct Entry {
        let image: CGImage
        let captured: TimeInterval
    }

    private(set) var entries: [WindowIdentity: Entry] = [:]
    private var expiry: Task<Void, Never>?
    private let lifetime: TimeInterval
    private(set) var generation = 0
    private var live: Set<WindowIdentity>?

    init(lifetime: TimeInterval = 15) { self.lifetime = lifetime }

    func retain(_ ids: Set<WindowIdentity>) {
        live = ids
        entries = entries.filter { ids.contains($0.key) }
    }

    func clear() {
        generation += 1
        expiry?.cancel()
        expiry = nil
        entries.removeAll()
    }

    func remove(_ id: WindowIdentity) { entries[id] = nil }

    func store(_ image: CGImage, for id: WindowIdentity) {
        guard live?.contains(id) != false else { return }
        entries[id] = Entry(image: image, captured: ProcessInfo.processInfo.systemUptime)
        if entries.count > PreviewSession.capacity,
           let oldest = entries.min(by: { $0.value.captured < $1.value.captured }) {
            remove(oldest.key)
        }
        if expiry == nil { expire() }
    }

    func expire() {
        let now = ProcessInfo.processInfo.systemUptime
        entries = entries.filter { now - $0.value.captured < lifetime }
        if expiry == nil, let first = entries.values.map(\.captured).min() {
            let delay = lifetime - (now - first)
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                self?.expiry = nil
                self?.expire()
            }
        }
    }
}

/// One instance per panel. A superseded load cannot publish a late image,
/// including to another panel through the shared cache.
@MainActor @Observable final class PreviewSession {
    typealias Snapshot = @MainActor (WindowIdentity, Int) async -> CGImage?
    typealias Discover = () async throws -> Snapshot
    static let capacity = 48
    static let concurrency = 3
    private var generation = 0
    private var revision = 0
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
              revision: Int = 0, discover: Discover = WindowCapture.discover) async {
        guard !Task.isCancelled else { return }
        guard permission.active, !identities.isEmpty else { clear(); return }
        permission.refresh()
        guard permission.active else { clear(); return }
        generation += 1
        let token = generation
        let cache = permission.cache
        let cacheToken = cache.generation
        let force = self.revision != revision
        self.revision = revision
        unavailable = false
        cache.expire()
        let now = ProcessInfo.processInfo.systemUptime
        var seen = Set<WindowIdentity>()
        let ids = identities.filter { seen.insert($0).inserted }.prefix(enlarged ? 1 : Self.capacity)
        var ready: [WindowIdentity: CGImage] = [:]
        var pending: [WindowIdentity] = []
        for id in ids {
            if let cached = cache.entries[id] {
                ready[id] = cached.image
                if !force && !enlarged && now - cached.captured < 1.5 { continue }
            }
            pending.append(id)
        }
        images = ready
        loading = !pending.isEmpty
        guard loading else { return }
        defer {
            if token == generation {
                loading = false
                if !permission.active || cache.generation != cacheToken { clear() }
            }
        }
        func current() -> Bool {
            !Task.isCancelled && generation == token && permission.active && cache.generation == cacheToken
        }

        do {
            // Only debounce search while the selection is changing.
            if enlarged { try await Task.sleep(for: .milliseconds(75)) }
            guard current() else { return }
            let capture = try await discover()
            guard current() else { return }
            let limit = enlarged ? 960 : 512
            await withTaskGroup(of: (WindowIdentity, CGImage?).self) { group in
                var queue = pending.makeIterator()
                for _ in 0..<Self.concurrency {
                    guard let id = queue.next() else { break }
                    group.addTask { (id, await capture(id, limit)) }
                }
                for await (id, image) in group {
                    guard current() else { group.cancelAll(); return }
                    images[id] = image
                    if let image {
                        if !enlarged && permission.reuseThumbnails { cache.store(image, for: id) }
                    } else { cache.remove(id) }
                    if let next = queue.next() {
                        group.addTask { (next, await capture(next, limit)) }
                    }
                }
            }
        } catch {
            guard current() else { return }
            for id in pending { images[id] = nil; cache.remove(id) }
        }
        guard generation == token, !Task.isCancelled else { return }
        permission.refresh()
        unavailable = images.isEmpty
    }
}
