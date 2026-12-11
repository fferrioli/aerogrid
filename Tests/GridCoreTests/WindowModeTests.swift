import XCTest
@testable import GridCore

extension DynamicEngineTests {
    func testModeChangesRejectStaleFocusOwnerAndWorkspaceBeforeWriting() throws {
        let first = try XCTUnwrap(backend.screen.windows?.first)
        backend.screen.focusedWindow = 2
        XCTAssertThrowsError(try engine.setWindowMode(.floating, for: first, requireFocus: true))
        var stale = first
        stale.pid += 1
        XCTAssertThrowsError(try engine.setWindowMode(.pinned, for: stale))
        stale = first
        stale.workspace = chat.workspace
        XCTAssertThrowsError(try engine.setWindowMode(.floating, for: stale))
        XCTAssertTrue(engine.map.undo.isEmpty)
        XCTAssertTrue(backend.windowMoves.isEmpty)
    }

    func testUnsupportedFloatRollsBackInsteadOfRecordingSuccess() throws {
        let first = try XCTUnwrap(backend.screen.windows?.first)
        let previous = backend.trees[external.workspace]
        // MapBackend stores trees but does not change actual window modes.
        XCTAssertThrowsError(try engine.setWindowMode(.pinned, for: first))
        XCTAssertEqual(backend.trees[external.workspace], previous)
        XCTAssertNil(engine.map.pending)
        XCTAssertTrue(engine.map.undo.isEmpty)
    }

    func testFloatingRoundTripRecoversNestedSplitAndPreservesEditedSiblings() throws {
        let window = try XCTUnwrap(backend.screen.windows?.first)
        let space = try XCTUnwrap(engine.map.spaces.first { $0.id == external.id })
        let pair = LayoutNode.root([LayoutNode(id: 1, pid: 1, weight: 2), LayoutNode(id: 2, pid: 1, weight: 3)], orientation: "v")
        let original = LayoutSnapshot(boot: window.boot, tree: .root([pair, LayoutNode(id: 4, pid: 2)]))
        let floated = try original.changingMode(of: window, to: .pinned, in: space, display: ultra, history: [])
        XCTAssertEqual(floated.tree.ids, [2, 4])
        XCTAssertEqual(floated.floating.first?.pinned, true)
        var before = MapCheckpoint(spaces: [space], families: [], fullscreens: [], homes: [], layouts: [:])
        before.layouts[space.id] = try original.json()
        var after = before
        after.layouts[space.id] = try floated.json()
        let history = [OrganizationUndo(label: "", before: before, after: after, topology: "")]
        var current = window
        current.floating = true
        current.pinned = true
        let restored = try floated.changingMode(of: current, to: .tiled, in: space, display: ultra, history: history)
        XCTAssertEqual(restored, original)
        var edited = floated
        edited.tree.children?[1].weight = 72
        let result = try edited.changingMode(of: current, to: .tiled, in: space, display: ultra, history: history)
        XCTAssertEqual(result.tree.children?[1].weight, 72)
        XCTAssertEqual(result.tree.ids, [2, 4, 1])
        XCTAssertTrue(result.floating.isEmpty)
    }
}
