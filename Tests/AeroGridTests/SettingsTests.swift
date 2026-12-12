import AppKit
import GridCore
import XCTest
@testable import AeroGrid

final class SettingsTests: XCTestCase {
    func testAddGestureAlwaysFindsAnUnusedCombinationUntilFull() throws {
        var draft = Configuration(backendPath: "/usr/bin/false")
        while draft.bindings.count < 128 {
            let next = try XCTUnwrap(GestureOptions.available(in: draft.bindings))
            draft.bindings.append(next)
            XCTAssertNil(GestureOptions.issue(draft))
        }
        XCTAssertNil(GestureOptions.available(in: draft.bindings))
    }

    func testConflictExplainsWhichGestureOrDisplayToFix() {
        var draft = Configuration(backendPath: "/usr/bin/false")
        draft.bindings.append(GestureBinding(fingers: 3, direction: .right, action: "overview"))
        XCTAssertEqual(GestureOptions.issue(draft), "Gesto repetido · 3 dedos · Sin tecla · → Derecha")
        draft.bindings.removeLast()
        draft.displayAssignments = ["builtin": "one", "external": "one"]
        XCTAssertEqual(GestureOptions.issue(draft), "Cada pantalla se puede asignar una sola vez.")
    }

    @MainActor func testSettingsResignAndCloseEndGestureTesting() throws {
        _ = NSApplication.shared
        let model = try OrganizerSandbox.model()
        defer { model.stop(); try? FileManager.default.removeItem(at: model.directory) }
        let delegate = ApplicationDelegate()
        delegate.model = model
        delegate.openSettings()
        let window = try XCTUnwrap(NSApp.windows.first { $0.delegate === delegate })
        model.testingGestures = true
        delegate.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
        XCTAssertFalse(model.testingGestures)
        model.testingGestures = true
        model.savingSettings = true
        XCTAssertFalse(delegate.windowShouldClose(window))
        model.savingSettings = false
        window.close()
        XCTAssertFalse(model.testingGestures)
        XCTAssertNil(window.contentView)
    }

    @MainActor func testMenuReflectsPauseAndDoesNotOfferEmptyUndo() throws {
        _ = NSApplication.shared
        let model = try OrganizerSandbox.model()
        defer { model.stop(); try? FileManager.default.removeItem(at: model.directory) }
        let delegate = ApplicationDelegate()
        delegate.model = model
        let active = delegate.makeActionsMenu()
        XCTAssertEqual(active.item(withTitle: "Tus espacios")?.isEnabled, true)
        XCTAssertEqual(active.item(withTitle: "Deshacer organización")?.isEnabled, false)
        model.setPaused(true)
        XCTAssertEqual(delegate.makeActionsMenu().item(withTitle: "Pausar AeroGrid")?.isEnabled, false)
        let deadline = Date().addingTimeInterval(2)
        while model.pauseChanging && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        let paused = delegate.makeActionsMenu()
        XCTAssertEqual(paused.item(withTitle: "Reanudar AeroGrid")?.isEnabled, true)
        XCTAssertEqual(paused.item(withTitle: "Tus espacios")?.isEnabled, false)
        XCTAssertEqual(paused.item(withTitle: "Ajustes…")?.isEnabled, true)
    }
}
