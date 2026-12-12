import AppKit
import XCTest
import GridCore
@testable import AeroGrid

@MainActor final class WindowModeTests: XCTestCase {
    func testContextMenuTargetsOriginalWindowAndReflectsMode() throws {
        let model = try OrganizerSandbox.model()
        defer { try? FileManager.default.removeItem(at: model.directory) }
        let original = try XCTUnwrap(model.desktop?.windows?.first)
        let menu = NSMenu()
        WindowModeItem.append(to: menu, model: model, window: original)
        XCTAssertEqual(menu.items.map(\.title), ["En mosaico", "Flotante", "Flotante por encima"])
        XCTAssertEqual(menu.items.map(\.state), [.on, .off, .off])
        var fullscreen = original
        fullscreen.nativeFullscreen = true
        WindowModeItem.append(to: menu, model: model, window: fullscreen)
        XCTAssertEqual(menu.items.count, 3)
        let pin = menu.items[2]
        _ = NSApplication.shared.sendAction(try XCTUnwrap(pin.action), to: pin.target, from: pin)
        let deadline = Date().addingTimeInterval(2)
        while model.hasPendingWork && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        let updated = try XCTUnwrap(model.desktop?.windows?.first { $0.identity == original.identity })
        XCTAssertEqual(updated.mode, .pinned)
        let next = NSMenu()
        WindowModeItem.append(to: next, model: model, window: updated)
        XCTAssertEqual(next.items.map(\.state), [.off, .off, .on])
    }

    func testFloatingThumbnailsStayReachableOnSmallCards() throws {
        let model = try OrganizerSandbox.model()
        defer { try? FileManager.default.removeItem(at: model.directory) }
        let original = try XCTUnwrap(model.desktop?.windows?.first { $0.id == 8 })
        let card = try XCTUnwrap(model.spaces.first { $0.workspace == original.workspace })
        model.setWindowMode(.floating, for: original)
        let deadline = Date().addingTimeInterval(2)
        while model.hasPendingWork && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        var frame = try XCTUnwrap(model.layout(card).floating.first)
        frame.x = 0.99; frame.y = 1.1
        let size = CGSize(width: 204, height: 88)
        let result = MiniLayoutView.floatingRect(frame, in: size, single: false)
        XCTAssertTrue(CGRect(origin: .zero, size: size).contains(result))
        XCTAssertGreaterThanOrEqual(result.width, 48)
        XCTAssertEqual(MiniLayoutView.floatingRect(frame, in: size, single: true).size, size)
    }
}

extension WindowModeTests {
    func testOnlyCoveredPinsWithMatchingOwnersProduceAnOverlay() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        var pin = WindowInfo(id: 12, pid: 31, workspace: "one", floating: true)
        pin.pinned = true
        func row(_ id: UInt32, _ pid: Int32, x: CGFloat = 100, layer: Int = 0) -> [String: Any] {
            ["kCGWindowLayer": layer, "kCGWindowNumber": id, "kCGWindowOwnerPID": pid,
             "kCGWindowBounds": CGRect(x: x, y: 100, width: 240, height: 156).dictionaryRepresentation]
        }
        func covered(_ rows: [[String: Any]]) -> CGRect? {
            PinnedWindows.covered([pin], rows: rows, screenHeight: screen.frame.maxY)[pin.identity]
        }
        let original = row(12, 31), cover = row(23, 55)
        XCTAssertEqual(covered([cover, original]), CGRect(x: 100, y: screen.frame.maxY - 256, width: 240, height: 156))
        XCTAssertNil(covered([original, cover]))
        XCTAssertNil(covered([cover, row(12, 87)]))
        XCTAssertNil(covered([row(23, 55, x: 380), original]))
        XCTAssertNil(covered([row(23, 55, layer: 3), original]))
        XCTAssertNil(covered([row(23, 55, x: 999999), row(12, 31, x: 999999)]))
    }
}

extension WindowModeTests {
    func testPinDoesNotActivateOnAppearanceOrPassThroughAndHandsOffOnlyOnce() throws {
        _ = NSApplication.shared
        let surface = PinSurface(size: CGSize(width: 240, height: 120), owner: WindowIdentity(id: 1, pid: 4, boot: "fixture"))
        let panel = NSPanel(contentRect: surface.bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = surface
        defer { panel.contentView = nil }
        var activations = 0
        surface.activate = { activations += 1 }
        func mouse(_ type: NSEvent.EventType, x: CGFloat = 24) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 20), modifierFlags: .shift,
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        }
        XCTAssertFalse(surface.handingOff)
        XCTAssertTrue(surface.subviews.isEmpty, "There must be no banner over the controls")
        surface.mouseDown(with: try mouse(.leftMouseDown))
        surface.mouseUp(with: try mouse(.leftMouseUp, x: 300))
        XCTAssertEqual(activations, 0)
        surface.mouseDown(with: try mouse(.leftMouseDown))
        surface.mouseUp(with: try mouse(.leftMouseUp))
        surface.mouseDown(with: try mouse(.leftMouseDown))
        surface.mouseUp(with: try mouse(.leftMouseUp))
        XCTAssertTrue(surface.handingOff)
        XCTAssertEqual(activations, 1)
        surface.stop()
        XCTAssertFalse(surface.current.value)
        XCTAssertNil(surface.activate)
    }
}
