import AppKit
import GridCore
import XCTest
@testable import AeroGrid

@MainActor final class WindowPreviewTests: XCTestCase {
    let id = WindowIdentity(id: 22, pid: 8, boot: "session")

    func preferences(_ access: @escaping () -> Bool = { true }, request: @escaping () -> Bool = { false }) -> PreviewPreferences {
        let key = "AeroGridTests.\(UUID())"
        let defaults = UserDefaults(suiteName: key)!
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: key) }
        return PreviewPreferences(defaults: defaults, access: access, request: request)
    }

    func testConsentOnlyOnExplicitEnableAndNeverDuringRefresh() async {
        var requests = 0, discoveries = 0, granted = false
        let permission = preferences({ granted }) { requests += 1; return false }
        let session = PreviewSession()
        let source: PreviewSession.Discover = { discoveries += 1; return { _, _ in nil } }
        permission.refresh()
        XCTAssertFalse(permission.enabled)
        await session.load([id], enlarged: false, permission: permission, discover: source)
        XCTAssertEqual(requests, 0)
        permission.setEnabled(true)
        permission.refresh()
        await session.load([id], enlarged: false, permission: permission, discover: source)
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(discoveries, 0)
        granted = true
        permission.refresh()
        XCTAssertTrue(permission.active)
        granted = false
        await session.load([id], enlarged: false, permission: permission, discover: source)
        XCTAssertFalse(permission.active)
        XCTAssertEqual(discoveries, 0)
        XCTAssertEqual(requests, 1)
    }

    func testOwnerMismatchAndInvalidDimensionsAreRejected() {
        XCTAssertTrue(WindowCapture.matches(id, id: 22, pid: 8))
        XCTAssertFalse(WindowCapture.matches(id, id: 23, pid: 8))
        XCTAssertFalse(WindowCapture.matches(id, id: 22, pid: 9))
        XCTAssertFalse(WindowCapture.matches(id, id: 22, pid: nil))
        XCTAssertNil(WindowCapture.pixelSize(.zero, limit: 512))
        XCTAssertNil(WindowCapture.pixelSize(CGSize(width: CGFloat.infinity, height: 300), limit: 512))
        XCTAssertEqual(WindowCapture.pixelSize(CGSize(width: 5120, height: 1440), limit: 512), CGSize(width: 512, height: 144))
        XCTAssertEqual(WindowCapture.pixelSize(CGSize(width: 800, height: 1600), limit: 960), CGSize(width: 480, height: 960))
    }

    func testSessionBoundsWorkAndDropsImagesOnDisableOrClose() async throws {
        let permission = preferences()
        permission.setEnabled(true)
        let session = PreviewSession()
        let ids = (1...100).map { WindowIdentity(id: UInt32($0), pid: 9, boot: "a") }
        let image = try XCTUnwrap(CGContext(data: nil, width: 12, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        let source: PreviewSession.Discover = { { identity, limit in
            XCTAssertEqual(limit, 512)
            return identity == ids[0] ? nil : image
        } }
        await session.load(ids, enlarged: false, permission: permission, discover: source)
        XCTAssertEqual(session.images.count, PreviewSession.capacity - 1)
        XCTAssertNil(session.images[ids[0]])
        XCTAssertNil(session.images[WindowIdentity(id: ids[1].id, pid: 9, boot: "b")])
        XCTAssertFalse(session.unavailable)
        await session.load(ids, enlarged: true, permission: permission) {
            { _, limit in XCTAssertEqual(limit, 960); return image }
        }
        XCTAssertEqual(Array(session.images.keys), [ids[0]])
        permission.setEnabled(false)
        await session.load(ids, enlarged: true, permission: permission, discover: source)
        XCTAssertTrue(session.images.isEmpty)
        permission.setEnabled(true)
        await session.load(ids, enlarged: false, permission: permission) {
            { _, _ in session.clear(); return image }
        }
        XCTAssertTrue(session.images.isEmpty)
        XCTAssertFalse(session.loading)
    }

    func testFailuresFallBackToIconsAndRetry() async {
        let permission = preferences()
        permission.setEnabled(true)
        let session = PreviewSession()
        await session.load([id], enlarged: false, permission: permission) { throw GridError.stale }
        XCTAssertTrue(session.unavailable)
        XCTAssertFalse(session.loading)
        await session.load([], enlarged: false, permission: permission) { XCTFail(); throw GridError.stale }
        XCTAssertFalse(session.unavailable)
    }

    func testRequestScopesToChosenDisplayOrSelectedSearchWindow() throws {
        let model = try OrganizerSandbox.model()
        defer { try? FileManager.default.removeItem(at: model.directory) }
        let displays = try XCTUnwrap(model.desktop?.displays)
        model.previewPreferences.setEnabled(true)
        XCTAssertTrue(PreviewRequest(model: model, displays: displays).windows.isEmpty)
        model.previewPreferences = preferences()
        model.previewPreferences.setEnabled(true)
        let request = PreviewRequest(model: model, displays: [displays[1]])
        XCTAssertEqual(request.windows.map(\.id), [9])
        model.organizerSearch = OrganizerSearch(query: "Terminal 2")
        let search = PreviewRequest(model: model, displays: [displays[1]])
        XCTAssertTrue(search.enlarged)
        XCTAssertEqual(search.windows.map(\.id), [8])
        model.organizerSearch = OrganizerSearch(query: "missing")
        XCTAssertTrue(PreviewRequest(model: model, displays: displays).windows.isEmpty)
    }
}

extension WindowPreviewTests {
    private func thumbnail() throws -> CGImage {
        try XCTUnwrap(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
    }

    func testBoundedParallelLoadingAndReopeningAcrossPanels() async throws {
        let prefs = preferences()
        prefs.setEnabled(true)
        let picture = try thumbnail()
        let ids = (0..<10).map { WindowIdentity(id: UInt32($0 + 1), pid: 8, boot: "session") }
        var discoveries = 0, captures = 0, inFlight = 0, peak = 0
        let source: PreviewSession.Discover = {
            discoveries += 1
            return { _, _ in
                inFlight += 1
                peak = max(inFlight, peak)
                captures += 1
                try? await Task.sleep(for: .milliseconds(10))
                inFlight -= 1
                return picture
            }
        }
        let hud = PreviewSession()
        await hud.load([ids[0]] + ids, enlarged: false, permission: prefs, discover: source)
        XCTAssertEqual(peak, PreviewSession.concurrency)
        XCTAssertEqual(captures, ids.count)
        hud.clear()
        let map = PreviewSession()
        await map.load(ids.reversed(), enlarged: false, permission: prefs, discover: source)
        XCTAssertEqual(map.images.count, ids.count)
        XCTAssertEqual(discoveries, 1)
        XCTAssertEqual(captures, ids.count)
        // Manual refresh bypasses the freshness window. The old thumbnail is
        // visible while refreshing but must disappear if the window is protected.
        await map.load([ids[0]], enlarged: false, permission: prefs, revision: 1) {
            XCTAssertNotNil(map.images[ids[0]])
            return { _, _ in nil }
        }
        XCTAssertTrue(map.unavailable)
        XCTAssertNil(prefs.cache.entries[ids[0]])
        await map.load([ids[1]], enlarged: false, permission: prefs, revision: 1, discover: source)
        XCTAssertEqual(discoveries, 1)
    }

    func testLargerSearchImageIsNeverRetainedAndDisableFlushesCache() async throws {
        let prefs = preferences()
        prefs.setEnabled(true)
        let small = try thumbnail(), large = try thumbnail()
        let session = PreviewSession()
        await session.load([id], enlarged: false, permission: prefs) { { _, _ in small } }
        await session.load([id], enlarged: true, permission: prefs) {
            XCTAssertTrue(session.images[self.id] === small)
            return { _, limit in XCTAssertEqual(limit, 960); return large }
        }
        XCTAssertTrue(session.images[id] === large)
        XCTAssertTrue(prefs.cache.entries[id]?.image === small)
        prefs.reuseThumbnails = false
        XCTAssertTrue(prefs.cache.entries.isEmpty)
        await session.load([id], enlarged: false, permission: prefs) { { _, _ in small } }
        XCTAssertTrue(session.images[id] === small)
        XCTAssertTrue(prefs.cache.entries.isEmpty)
        prefs.reuseThumbnails = true
        await session.load([id], enlarged: false, permission: prefs) { { _, _ in small } }
        prefs.setEnabled(false)
        XCTAssertTrue(prefs.cache.entries.isEmpty)
    }

    func testExpiryOwnerChangeAndLateResultsCannotRestoreOldContent() async throws {
        let picture = try thumbnail()
        let cache = ThumbnailCache(lifetime: 0.025)
        cache.store(picture, for: id)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(cache.entries.isEmpty, "Expiry must run without reopening the panel")
        let other = WindowIdentity(id: id.id, pid: id.pid, boot: "next-session")
        cache.store(picture, for: id)
        cache.retain([other])
        cache.store(picture, for: id)
        XCTAssertTrue(cache.entries.isEmpty)

        var allowed = true
        let prefs = preferences({ allowed })
        prefs.setEnabled(true)
        let session = PreviewSession()
        await session.load([id], enlarged: false, permission: prefs) {
            { _, _ in session.clear(); return picture }
        }
        XCTAssertTrue(prefs.cache.entries.isEmpty)
        await session.load([id], enlarged: false, permission: prefs) {
            { _, _ in allowed = false; return picture }
        }
        XCTAssertFalse(prefs.active)
        XCTAssertTrue(session.images.isEmpty)
        XCTAssertTrue(prefs.cache.entries.isEmpty)
    }
}
