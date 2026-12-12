import XCTest
@testable import GridCore

extension DynamicEngineTests {
    func testUndoWhileViewingReservedCardDoesNotReimportIt() throws {
        let id = try engine.createSpace(nearID: external.id, displayID: ultra.id)
        let removed = try XCTUnwrap(engine.map.spaces.first { $0.id == id })
        try engine.jump(cellID: id, displayID: ultra.id)
        try engine.undo()
        try engine.refresh()
        XCTAssertFalse(engine.map.spaces.contains { $0.workspace == removed.workspace })
        XCTAssertEqual(engine.currentSpace(on: ultra)?.id, external.id)
        XCTAssertNil(engine.map.layouts[id])
        XCTAssertFalse(engine.map.cursors.values.contains(id))
    }

    func testSecondUndoAfterVisitingRestoredSingleWindowAcceptsMeasuredWidth() throws {
        let window = try XCTUnwrap(backend.screen.windows?.first?.identity)
        let id = try engine.createSpace(nearID: external.id, displayID: ultra.id, moving: window)
        let card = try XCTUnwrap(engine.map.spaces.first { $0.id == id })
        try engine.jump(cellID: id, displayID: ultra.id)
        try engine.moveWindow(window, to: external.id)
        try engine.undo()
        try engine.jump(cellID: id, displayID: ultra.id, focusing: window)
        backend.trees[card.workspace]?.tree.children?[0].weight = ultra.width
        XCTAssertEqual(backend.trees[card.workspace]?.tree.children?.first?.weight, ultra.width)
        try engine.undo()
        try engine.refresh()
        XCTAssertFalse(engine.map.spaces.contains { $0.id == id })
        XCTAssertEqual(engine.currentSpace(on: ultra)?.id, external.id)
        XCTAssertEqual(Set(try backend.windows(workspace: external.workspace)), [1, 2])
    }

    func testUndoEmptyCreationKeepsRecentLayoutAndDoesNotMoveAnyWindows() throws {
        let id = try engine.createSpace(nearID: external.id, displayID: ultra.id)
        backend.trees[external.workspace]?.tree.children?[0].weight = 11
        backend.windowMoves.removeAll()
        try engine.undo()
        XCTAssertTrue(backend.windowMoves.isEmpty)
        XCTAssertNil(engine.map.layouts[id])
        XCTAssertEqual(backend.trees[external.workspace]?.tree.children?.first?.weight, 11)
    }

    func testFailedUndoLeavesHistoryAndCurrentWindowsReadyForRetry() throws {
        let window = try XCTUnwrap(backend.screen.windows?.first?.identity)
        let id = try engine.createSpace(nearID: external.id, displayID: ultra.id, moving: window)
        let card = try XCTUnwrap(engine.map.spaces.first { $0.id == id })
        let history = engine.map.undo
        backend.failNextRestore = external.workspace
        XCTAssertThrowsError(try engine.undo())
        XCTAssertEqual(engine.map.undo, history)
        XCTAssertEqual(try backend.windows(workspace: card.workspace), [window.id])
        XCTAssertNil(engine.map.pending)
        try engine.undo()
        XCTAssertFalse(engine.map.spaces.contains { $0.id == id })
    }

    func testFailedUndoOfVisibleEmptyKeepsItAndCanBeRetried() throws {
        let id = try engine.createSpace(nearID: external.id, displayID: ultra.id)
        try engine.jump(cellID: id, displayID: ultra.id)
        backend.failActivation = external.workspace
        let history = engine.map.undo
        XCTAssertThrowsError(try engine.undo())
        XCTAssertEqual(engine.map.undo, history)
        XCTAssertEqual(engine.currentSpace(on: ultra)?.id, id)
        backend.failActivation = nil
        try engine.undo()
        XCTAssertEqual(engine.currentSpace(on: ultra)?.id, external.id)
    }

    func testUndoRefusesToForgetPendingWindowOnRemovedCard() throws {
        let id = try engine.createSpace(nearID: external.id, displayID: ultra.id)
        let card = try XCTUnwrap(engine.map.spaces.first { $0.id == id })
        backend.screen.windowHomes?.append(WindowHome(id: 89, pid: 12, boot: "test", workspace: card.workspace))
        XCTAssertThrowsError(try engine.undo())
        XCTAssertTrue(engine.map.spaces.contains { $0.id == id })
    }
}

extension DynamicEngineTests {
    func testNamingTemporaryCardKeepsItsPlaceAndSetupRestoresCustomTitle() throws {
        let window = try XCTUnwrap(backend.screen.windows?.first?.identity)
        let id = try engine.createSpace(nearID: external.id, displayID: ultra.id, moving: window)
        try engine.renameSpace(id, name: "  Diseño  ")
        try engine.moveWindow(window, to: external.id)
        let saved = try engine.makeSetup(name: "Trabajo")
        XCTAssertTrue(saved.spaces.contains { $0.spaceID == id && $0.name == "Diseño" && $0.automaticName == false })
        try engine.removeEmptySpace(id)
        _ = try engine.applySetup(saved)
        let space = try XCTUnwrap(engine.map.spaces.first { $0.id == id })
        XCTAssertEqual(space.name, "Diseño")
        XCTAssertEqual(space.automaticName, false)
        XCTAssertNil(space.createdForWindow)
        try engine.useAutomaticName(id)
        XCTAssertEqual(engine.map.spaces.first { $0.id == id }?.automaticName, true)
        try engine.undo()
        XCTAssertEqual(engine.map.spaces.first { $0.id == id }?.automaticName, false)
    }

    func testJumpValidatesWindowBeforeSwitchingAndAgainBeforeFocus() throws {
        let window = try XCTUnwrap(backend.screen.windows?.first { $0.id == 2 }?.identity)
        let previous = backend.activations.count
        XCTAssertThrowsError(try engine.jump(cellID: chat.id, displayID: laptop.id, focusing: window))
        XCTAssertEqual(backend.activations.count, previous)
        try engine.jump(cellID: external.id, displayID: ultra.id, focusing: window)
        XCTAssertEqual(backend.screen.focusedWindow, window.id)
        let windowWorkspace = external.workspace
        backend.onRestore = { [weak backend] workspace in
            guard workspace == windowWorkspace else { return }
            backend?.onRestore = nil
            backend?.screen.windows?[1].pid += 1
        }
        XCTAssertThrowsError(try engine.jump(cellID: external.id, displayID: ultra.id, focusing: window))
    }

    func testBlackoutDoesNotConsumeUndoOrAddAnOrganization() throws {
        let id = try engine.createSpace(nearID: external.id, displayID: ultra.id)
        let history = engine.map.undo
        let windows = backend.screen.windows!
        backend.setWindows([])
        XCTAssertThrowsError(try engine.undo())
        XCTAssertThrowsError(try engine.removeEmptySpace(id))
        XCTAssertEqual(history, engine.map.undo)
        backend.setWindows(windows)
        try engine.undo()
        XCTAssertFalse(engine.map.spaces.contains { $0.id == id })
    }
}
