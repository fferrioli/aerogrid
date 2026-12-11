import XCTest
@testable import GridCore

extension DynamicEngineTests {
    private func dropOnPlus() throws -> (WindowIdentity, Space) {
        let window = try XCTUnwrap(backend.screen.windows?.first?.identity)
        let id = try engine.createSpace(nearID: external.id, displayID: ultra.id, moving: window)
        let card = try XCTUnwrap(engine.map.spaces.first { $0.id == id })
        XCTAssertEqual(card.createdForWindow, true)
        return (window, card)
    }

    func testTemporaryCardRetiresWithMoveAndUndoRestoresBoth() throws {
        let (window, card) = try dropOnPlus()
        let saved = try JSONDecoder().decode(RuntimeState.self, from: JSONEncoder().encode(engine.state))
        engine = try DynamicEngine(configuration: config, state: saved, backend: backend)
        let count = engine.map.undo.count
        try engine.moveWindow(window, to: external.id)
        try engine.refresh()
        XCTAssertFalse(engine.map.spaces.contains { $0.id == card.id })
        XCTAssertNil(engine.map.layouts[card.id])
        XCTAssertNil(engine.map.placeTemplates?[card.id])
        XCTAssertEqual(engine.map.undo.count, count + 1)
        try engine.undo()
        XCTAssertEqual(try backend.windows(workspace: card.workspace), [window.id])
        XCTAssertTrue(engine.map.spaces.contains { $0.id == card.id && $0.createdForWindow == true })
        try engine.undo()
        XCTAssertFalse(engine.map.spaces.contains { $0.id == card.id })
    }

    func testLastWindowLeavingVisibleTemporarySpaceFollowsNewStack() throws {
        let (window, card) = try dropOnPlus()
        try engine.jump(cellID: card.id, displayID: ultra.id)
        try engine.placeWindow(window, in: external.id, group: [2], placement: .stack)
        try engine.refresh()
        XCTAssertEqual(backend.screen.visible[ultra.monitor], external.workspace)
        XCTAssertFalse(engine.map.spaces.contains { $0.id == card.id })
        XCTAssertEqual(Set(backend.trees[external.workspace]?.tree.ids ?? []), [1, 2])
        try engine.undo()
        XCTAssertEqual(try backend.windows(workspace: card.workspace), [window.id])
    }

    func testVisibleTemporarySpaceRollsBackIfActivationFails() throws {
        let (window, card) = try dropOnPlus()
        try engine.jump(cellID: card.id, displayID: ultra.id)
        backend.ignoreActivation = external.workspace
        XCTAssertThrowsError(try engine.moveWindow(window, to: external.id))
        XCTAssertEqual(backend.screen.visible[ultra.monitor], card.workspace)
        XCTAssertEqual(try backend.windows(workspace: card.workspace), [window.id])
        XCTAssertNil(engine.map.pending)
    }

    func testTemporarySpaceCanBeKeptAndManualEmptyIsNeverRetired() throws {
        let (window, card) = try dropOnPlus()
        try engine.keepSpace(card.id)
        let manual = try engine.createSpace(nearID: external.id, displayID: ultra.id)
        try engine.moveWindow(window, to: manual)
        try engine.moveWindow(window, to: external.id)
        for id in [card.id, manual] {
            XCTAssertTrue(engine.map.spaces.contains { $0.id == id && !$0.isDormant && $0.createdForWindow == nil })
        }
    }

    func testOnlyLastMoveRetiresCardAndAnotherPlusDoesNotLeaveHolesInInventory() throws {
        let (window, card) = try dropOnPlus()
        let other = try XCTUnwrap(backend.screen.windows?.first { $0.id == 2 }?.identity)
        try engine.moveWindow(other, to: card.id)
        try engine.moveWindow(window, to: external.id)
        XCTAssertTrue(engine.map.spaces.contains { $0.id == card.id })
        let next = try engine.createSpace(nearID: card.id, displayID: ultra.id, moving: other)
        XCTAssertFalse(engine.map.spaces.contains { $0.id == card.id })
        XCTAssertTrue(engine.map.spaces.contains { $0.id == next })
    }

    func testPendingHomeAndAppQuitNeverTriggerCleanup() throws {
        let (window, card) = try dropOnPlus()
        backend.screen.windowHomes?.append(WindowHome(id: 99, pid: 99, boot: "test", workspace: card.workspace))
        try engine.moveWindow(window, to: external.id)
        XCTAssertTrue(engine.map.spaces.contains { $0.id == card.id })
        try engine.moveWindow(window, to: card.id)
        backend.setWindows(backend.screen.windows!.filter { $0.identity != window })
        try engine.refresh()
        XCTAssertTrue(engine.map.spaces.contains { $0.id == card.id })
    }

    func testUndoWhileViewingNewCardDoesNotImportAnEmptyCopy() throws {
        let (_, card) = try dropOnPlus()
        try engine.jump(cellID: card.id, displayID: ultra.id)
        try engine.undo()
        try engine.refresh()
        XCTAssertEqual(backend.screen.visible[ultra.monitor], external.workspace)
        XCTAssertFalse(engine.map.spaces.contains { $0.workspace == card.workspace })
    }

    func testCrossDisplayMoveRetiresVisibleTemporaryCardWithoutStealingDestination() throws {
        let (window, card) = try dropOnPlus()
        try engine.jump(cellID: card.id, displayID: ultra.id)
        try engine.moveWindow(window, to: chat.id)
        try engine.refresh()
        XCTAssertFalse(engine.map.spaces.contains { $0.id == card.id })
        XCTAssertEqual(backend.screen.visible[laptop.monitor], chat.workspace)
        XCTAssertEqual(backend.screen.visible[ultra.monitor], external.workspace)
        XCTAssertEqual(Set(try backend.windows(workspace: chat.workspace)), [1, 3])
    }
}
