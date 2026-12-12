import XCTest
@testable import GridCore

extension DynamicEngineTests {
    /// A previously edited exclusive card was stored on the laptop while
    /// WindowServer placed its exact fullscreen window on the external screen.
    private func visitingFullscreen() throws -> FullscreenLink {
        var apps = try XCTUnwrap(backend.screen.windows)
        apps[0].workspace = chat.workspace
        apps[0].monitor = laptop.monitor
        apps[0].nativeFullscreen = true
        apps[0].nativeSpace = "fullscreen"
        apps[0].nativeMonitor = ultra.monitor
        backend.setWindows(apps)
        backend.screen.nativeVisible = [ultra.monitor: apps[0].id]
        try engine.refresh()
        var saved = engine.state
        saved.dynamicMap?.fullscreens[0].manuallyEdited = true
        let link = try XCTUnwrap(saved.dynamicMap?.fullscreens.first)
        XCTAssertNotEqual(link.homeID, link.spaceID)
        let slot = try XCTUnwrap(saved.dynamicMap?.spaces.firstIndex { $0.id == link.spaceID })
        saved.dynamicMap?.spaces[slot].boardID = "builtin"
        saved.dynamicMap?.spaces[slot].preferredRole = "builtin"
        saved.dynamicMap?.spaces[slot].preferredDisplay = laptop.id
        engine = try DynamicEngine(configuration: config, state: saved, backend: backend)
        try engine.refresh()
        return link
    }

    private func endVisitingFullscreen(workspace: String) throws {
        var apps = try XCTUnwrap(backend.screen.windows)
        apps[0].workspace = workspace
        apps[0].nativeFullscreen = false
        apps[0].nativeSpace = "normal"
        apps[0].nativeMonitor = nil
        backend.setWindows(apps)
        backend.screen.nativeVisible = [:]
    }

    func testPreparedExitAdoptsTheExactDestinationOnceWithoutMovingOrRefocusing() throws {
        let link = try visitingFullscreen()
        let plan = try XCTUnwrap(backend.exitPlans.last?.first)
        XCTAssertEqual(plan.source, chat.workspace)
        XCTAssertEqual(plan.displayID, ultra.id)
        XCTAssertEqual(plan.window, link.identity)
        let count = backend.exitPlans.count
        let cards = engine.map.spaces.count
        try engine.refresh()
        XCTAssertEqual(backend.exitPlans.count, count)
        try endVisitingFullscreen(workspace: plan.destination)
        backend.screen.visible[ultra.monitor] = plan.destination
        try engine.refreshForOverview()
        XCTAssertTrue(engine.map.fullscreens.isEmpty)
        XCTAssertEqual(engine.map.spaces.count, cards)
        XCTAssertEqual(engine.currentSpace(on: ultra)?.id, link.spaceID)
        XCTAssertEqual(engine.currentSpace(on: laptop)?.id, chat.id)
        XCTAssertEqual(try backend.windows(workspace: chat.workspace), [3])
        XCTAssertTrue(backend.windowMoves.isEmpty)
        XCTAssertTrue(backend.activations.isEmpty)
        XCTAssertEqual(backend.exitPlans.last, [])
        try engine.jump(cellID: external.id, displayID: ultra.id)
        XCTAssertTrue(engine.eligibleSpaces(on: ultra).contains(link.spaceID))
        XCTAssertFalse(engine.eligibleSpaces(on: laptop).contains(link.spaceID))
        try engine.jump(cellID: link.spaceID, displayID: ultra.id)
        XCTAssertEqual(engine.currentSpace(on: ultra)?.id, link.spaceID)
    }

    func testExitWithoutHandoffPreservesThePhysicalHostAfterNavigation() throws {
        let link = try visitingFullscreen()
        try endVisitingFullscreen(workspace: chat.workspace)
        try engine.refresh()
        XCTAssertTrue(backend.windowMoves.isEmpty)
        try engine.refresh()
        XCTAssertEqual(backend.windowMoves, [link.identity.id])
        XCTAssertEqual(engine.currentSpace(on: ultra)?.id, link.spaceID)
        XCTAssertEqual(engine.currentSpace(on: laptop)?.id, chat.id)
        try engine.jump(cellID: external.id, displayID: ultra.id)
        XCTAssertTrue(engine.eligibleSpaces(on: ultra).contains(link.spaceID))
        XCTAssertFalse(engine.eligibleSpaces(on: laptop).contains(link.spaceID))
    }

    func testLaterWorkspaceSelectionSurvivesFullscreenExitConfirmation() throws {
        let link = try visitingFullscreen()
        try endVisitingFullscreen(workspace: chat.workspace)
        try engine.refresh()
        let other = config.grids[1].cells[0]
        backend.screen.visible[ultra.monitor] = other.workspace
        try engine.refresh()
        XCTAssertTrue(backend.activations.isEmpty)
        XCTAssertEqual(engine.currentSpace(on: ultra)?.id, other.id)
        XCTAssertTrue(engine.eligibleSpaces(on: ultra).contains(link.spaceID))
    }

    func testDockTransitionDoesNotCancelTheRouteOrForgetTheExitDisplay() throws {
        let link = try visitingFullscreen()
        let plan = try XCTUnwrap(backend.exitPlans.last?.first)
        let sent = backend.exitPlans.count
        backend.screen.windows?[0].nativeMonitor = nil
        backend.screen.windows?[0].nativeSpace = "unknown"
        backend.screen.nativeVisible = [:]
        try engine.refresh()
        XCTAssertEqual(backend.exitPlans.count, sent)
        try endVisitingFullscreen(workspace: plan.destination)
        // By the time the controller samples again the user has navigated away.
        backend.screen.visible[ultra.monitor] = config.grids[1].cells[0].workspace
        try engine.refresh()
        XCTAssertTrue(backend.activations.isEmpty)
        XCTAssertTrue(backend.windowMoves.isEmpty)
        XCTAssertTrue(engine.eligibleSpaces(on: ultra).contains(link.spaceID))
        XCTAssertFalse(engine.eligibleSpaces(on: laptop).contains(link.spaceID))
    }

    func testUncertainExitCannotSurviveANewDesktopOrBackendSession() throws {
        let link = try visitingFullscreen()
        let prior = backend.screen
        var absent = prior
        absent.windows?.removeFirst()
        absent.nativeVisible = [:]
        func plans(_ desktop: Desktop) -> [FullscreenExit] {
            FullscreenExit.plans(map: engine.map, desktop: desktop, previous: [link.identity: prior])
        }
        XCTAssertEqual(plans(absent).count, 1)
        var restarted = absent
        restarted.backendSession = "new"
        XCTAssertTrue(plans(restarted).isEmpty)
        var changed = absent
        changed.visible[ultra.monitor] = "unrelated"
        XCTAssertTrue(plans(changed).isEmpty)
        absent.windowHomes?.removeAll { $0.id == link.identity.id }
        XCTAssertTrue(plans(absent).isEmpty)
    }

    func testExitHintsAreClearedWhenHiddenAndNeverUseOccupiedWorkspaces() throws {
        let link = try visitingFullscreen()
        let plan = try XCTUnwrap(backend.exitPlans.last?.first)
        var occupied = backend.screen
        occupied.windowHomes?.append(WindowHome(id: 884, pid: 92, boot: "test", workspace: plan.destination))
        XCTAssertTrue(FullscreenExit.plans(map: engine.map, desktop: occupied).isEmpty)
        try engine.jump(cellID: external.id, displayID: ultra.id)
        XCTAssertEqual(backend.exitPlans.last, [])
        try engine.jump(cellID: link.spaceID, displayID: ultra.id)
        XCTAssertEqual(backend.exitPlans.last, [plan])
    }
}
