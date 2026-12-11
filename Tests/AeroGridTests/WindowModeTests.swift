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
