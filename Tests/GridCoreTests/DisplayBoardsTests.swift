import XCTest
@testable import GridCore

extension DynamicEngineTests {
    /// A fullscreen window is on the laptop while another window from the same
    /// workspace is still on the external display.
    private func splitAcrossDisplays() throws -> Space {
        backend.screen.windows?[0].nativeFullscreen = true
        backend.screen.windows?[0].monitor = ultra.monitor
        backend.screen.windows?[0].nativeMonitor = laptop.monitor
        backend.screen.nativeHomes = [external.workspace: laptop.monitor]
        try engine.refreshForOverview()
        return try XCTUnwrap(engine.map.spaces.first { $0.nativeWindow?.id == 1 })
    }

    func testOverviewUsesFreshInventoryAndAvoidsPollingAllLayoutsOnStableOpen() throws {
        backend.calls = []
        backend.screen.windows?[0].title = "Updated title"
        try engine.refreshForOverview()
        XCTAssertEqual(backend.calls, ["desktop"])
        XCTAssertEqual(engine.observed?.windows?.first?.title, "Updated title")
        var incoming = WindowInfo(id: 200, workspace: "new-browser")
        incoming.monitor = laptop.monitor
        backend.setWindows(backend.screen.windows! + [incoming])
        try engine.refreshForOverview()
        let selection = try NavigationSelection(map: engine.map, configuration: config, desktop: XCTUnwrap(engine.observed),
                                                scope: .active, displayID: laptop.id)
        let card = try XCTUnwrap(selection.boards.spaces(on: laptop).first { $0.workspace == incoming.workspace })
        XCTAssertTrue(selection.eligible[laptop.id]?.contains(card.id) == true)
        XCTAssertTrue(backend.activations.isEmpty)
    }

    func testPhysicalFullscreenAndNormalSiblingStayOnTheirOwnBoards() throws {
        let native = try splitAcrossDisplays()
        let saved = engine.map.spaces
        let boards = DisplayBoards(map: engine.map, configuration: config, desktop: backend.screen)
        XCTAssertEqual(Set(boards.spaces(on: laptop).map(\.id)), [chat.id, native.id])
        XCTAssertEqual(boards.spaces(on: ultra).map(\.id), [external.id])
        XCTAssertEqual(boards.eligible(on: laptop), [chat.id, native.id])
        XCTAssertEqual(boards.eligible(on: ultra), [external.id])
        XCTAssertEqual(boards.reservedRects(on: ultra), [native.rect])
        XCTAssertEqual(engine.contents(of: native).map(\.id), [1])
        try engine.jump(cellID: native.id, displayID: laptop.id)
        XCTAssertEqual(engine.currentSpace(on: laptop)?.id, native.id)
        XCTAssertEqual(engine.currentSpace(on: ultra)?.id, external.id)
        XCTAssertEqual(engine.map.spaces, saved)
    }

    func testRejectedPickerSwitchDoesNotReplayEitherUnchangedDisplay() throws {
        let target = try splitAcrossDisplays()
        let before = backend.screen
        backend.failActivation = target.workspace
        var restores = 0
        var refocuses = 0
        backend.onRestore = { _ in restores += 1 }
        backend.onMonitorFocus = { _ in refocuses += 1 }
        backend.calls = []
        XCTAssertThrowsError(try engine.jump(cellID: target.id, displayID: laptop.id))
        XCTAssertEqual(backend.calls.filter { $0.hasPrefix("activate:") }, ["activate:\(target.workspace)"])
        XCTAssertEqual(restores, 0)
        XCTAssertEqual(refocuses, 0)
        XCTAssertEqual(backend.screen, before)
        backend.failActivation = nil
        try engine.jump(cellID: target.id, displayID: laptop.id)
        XCTAssertEqual(backend.screen.nativeVisible?[laptop.monitor], 1)
        XCTAssertEqual(backend.screen.visible[ultra.monitor], before.visible[ultra.monitor])
    }

    func testCollisionUsesAFreeSlotForBothNavigationAndPickingAndDoesNotRewriteBoards() throws {
        let native = try splitAcrossDisplays()
        var saved = engine.state
        let index = try XCTUnwrap(saved.dynamicMap?.spaces.firstIndex { $0.id == chat.id })
        saved.dynamicMap?.spaces[index].rect = native.rect
        engine = try DynamicEngine(configuration: config, state: saved, backend: backend)
        var selection = try NavigationSelection(map: engine.map, configuration: config, desktop: backend.screen,
                                                scope: .active, displayID: laptop.id)
        let cards = selection.boards.spaces(on: laptop)
        let host = try XCTUnwrap(cards.first { $0.id == chat.id })
        let visitor = try XCTUnwrap(cards.first { $0.id == native.id })
        XCTAssertEqual(host.rect, native.rect)
        XCTAssertFalse(host.rect.overlaps(visitor.rect))
        XCTAssertTrue(selection.step(.right))
        XCTAssertEqual(selection.selected[laptop.id]?.spaceID, native.id)
        try engine.commitNavigation(selection)
        XCTAssertEqual(engine.map.spaces, saved.dynamicMap?.spaces)
        XCTAssertEqual(backend.screen.nativeVisible?[laptop.monitor], 1)
    }

    func testMovingNativeWindowBetweenPreviewAndCommitRejectsOldScreenWithoutSwitching() throws {
        let native = try splitAcrossDisplays()
        var selection = try NavigationSelection(map: engine.map, configuration: config, desktop: backend.screen,
                                                scope: .active, displayID: laptop.id)
        let direction = try XCTUnwrap(selection.neighbors(on: laptop.id).first { $0.value == native.id }?.key)
        XCTAssertTrue(selection.step(direction))
        backend.screen.windows?[0].nativeMonitor = ultra.monitor
        XCTAssertThrowsError(try engine.commitNavigation(selection))
        XCTAssertThrowsError(try engine.jump(cellID: native.id, displayID: laptop.id))
        XCTAssertThrowsError(try engine.jump(cellID: chat.id, displayID: "disconnected"))
        XCTAssertTrue(engine.eligibleSpaces(on: ultra).contains(native.id))
        XCTAssertTrue(backend.activations.isEmpty)
    }

    func testUnavailableDisplayPreferenceAndCurrentWorkspaceRemainReachable() throws {
        var map = engine.map
        let index = try XCTUnwrap(map.spaces.firstIndex { $0.id == chat.id })
        map.spaces[index].preferredDisplay = "unplugged"
        var desktop = backend.screen
        desktop.visible.removeValue(forKey: laptop.monitor)
        let fallback = DisplayBoards(map: map, configuration: config, desktop: desktop)
        XCTAssertTrue(fallback.eligible(on: laptop).contains(chat.id))
        desktop.visible[ultra.monitor] = chat.workspace
        let moved = DisplayBoards(map: map, configuration: config, desktop: desktop)
        XCTAssertFalse(moved.contains(chat.id, on: laptop))
        XCTAssertTrue(moved.eligible(on: ultra).contains(chat.id))
        XCTAssertEqual(map.spaces[index].preferredDisplay, "unplugged")
    }

    func testPlusExcludesSlotsOccupiedOnEitherTheSavedOrThePhysicalBoard() throws {
        let native = try splitAcrossDisplays()
        let boards = DisplayBoards(map: engine.map, configuration: config, desktop: backend.screen)
        let visitor = try XCTUnwrap(boards.spaces(on: laptop).first { $0.id == native.id })
        XCTAssertThrowsError(try engine.createSpace(nearID: nil, displayID: laptop.id, row: visitor.row, column: visitor.column))
        let id = try engine.createSpace(nearID: external.id, displayID: ultra.id)
        XCTAssertNotEqual(engine.map.spaces.first { $0.id == id }?.rect, native.rect)
        XCTAssertEqual(engine.map.spaces.first { $0.id == native.id }, native)
        try engine.undo()
        XCTAssertFalse(engine.map.spaces.contains { $0.id == id })
    }

    func testFullscreenSwapAndDropOnItsActualScreenUseTheDisplayedSlotsAndUndo() throws {
        let native = try splitAcrossDisplays()
        let saved = engine.map.spaces
        let home = try XCTUnwrap(saved.first { $0.id == chat.id })
        XCTAssertThrowsError(try engine.moveSpace(native.id, to: external.id))
        try engine.moveSpace(native.id, to: chat.id)
        let swapped = try XCTUnwrap(engine.map.spaces.first { $0.id == native.id })
        XCTAssertEqual(swapped.board, home.board)
        XCTAssertEqual(swapped.rect, home.rect)
        try engine.undo()
        XCTAssertEqual(engine.map.spaces, saved)
        let empty = try engine.createSpace(nearID: native.id, displayID: laptop.id)
        let target = try XCTUnwrap(engine.map.spaces.first { $0.id == empty })
        try engine.moveWindow(XCTUnwrap(native.nativeWindow), to: empty)
        let boards = DisplayBoards(map: engine.map, configuration: config, desktop: backend.screen)
        XCTAssertEqual(boards.spaces(on: laptop).first { $0.id == native.id }?.rect, target.rect)
        XCTAssertTrue(boards.contains(empty, on: laptop))
        XCTAssertTrue(backend.activations.isEmpty)
        try engine.undo()
        XCTAssertEqual(engine.map.spaces.first { $0.id == native.id }, native)
    }
}
