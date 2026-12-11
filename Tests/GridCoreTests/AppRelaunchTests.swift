import XCTest
@testable import GridCore

final class AppRelaunchTests: XCTestCase {
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    private var processes: Set<Int32> = [10, 20]
    private let original = WindowInfo(id: 1, pid: 10, workspace: "home", bundleID: "test.editor")
    private let neighbor = WindowInfo(id: 2, pid: 20, workspace: "launch", bundleID: "test.neighbor")
    private let laptop = Display(id: "laptop", monitor: 1, name: "Laptop", builtin: true, width: 1710, height: 1073)

    private func fixture(
        fullscreen: Bool = false, shared: Bool = false, homeTemplate: Bool = false
    ) throws -> (DynamicEngine, MapBackend) {
        let config = Configuration(backendPath: "/unused")
        var map = SpaceMap(configuration: config)
        map.version = 3
        map.spaces = [
            Space(id: "home", name: "Home", row: 0, column: 0, workspace: original.workspace,
                  preferredRole: shared ? "external" : "builtin"),
            Space(id: "launch", name: "Launch", row: 0, column: 1, workspace: neighbor.workspace,
                  preferredRole: "builtin")
        ]
        if homeTemplate {
            map.placeTemplates = ["home": PlaceTemplate(tree: TemplateNode(orientation: "h", layout: "tiles", children: [
                TemplateNode(weight: 1, slot: TemplateSlot(bundleID: original.bundleID, ordinal: 0))
            ]), capturedAt: clock)]
        }
        var state = RuntimeState()
        state.dynamicMap = map
        let backend = MapBackend(Desktop(displays: [laptop], visible: [1: neighbor.workspace], focusedMonitor: 1))
        var window = original
        window.nativeFullscreen = fullscreen
        window.nativeSpace = fullscreen ? "fullscreen" : "normal"
        let members = shared ? [WindowInfo(id: 3, pid: 20, workspace: "home", bundleID: "test.shared"), neighbor] : [neighbor]
        backend.setWindows(members + [window])
        let engine = try DynamicEngine(configuration: config, state: state, backend: backend,
                                       isProcessAlive: { self.processes.contains($0) }, now: { self.clock })
        try engine.refresh()
        backend.windowMoves.removeAll()
        _ = engine.consumeDiagnosticEvents()
        return (engine, backend)
    }

    private func replacement(workspace: String = "launch", nativeSpace: String = "normal") -> WindowInfo {
        WindowInfo(id: 11, pid: 11, workspace: workspace, bundleID: original.bundleID,
                   nativeMonitor: 1, nativeSpace: nativeSpace)
    }

    private func removeOriginal(from backend: MapBackend, processExited: Bool = true) {
        if processExited { processes.remove(original.pid) }
        backend.setWindows(backend.screen.windows!.filter { $0.id != original.id })
    }

    private func open(_ window: WindowInfo, on backend: MapBackend) {
        processes.insert(window.pid)
        backend.setWindows(backend.screen.windows! + [window])
    }

    func testWindowDisappearsDuringUpdateThenReturnsToItsDormantCard() throws {
        let (engine, backend) = try fixture()
        let saved = try XCTUnwrap(engine.map.spaces.first { $0.id == "home" })
        removeOriginal(from: backend, processExited: false)
        try engine.refresh()
        XCTAssertTrue(engine.map.spaces.first { $0.id == saved.id }?.isDormant == true)

        clock.addTimeInterval(36)
        processes.remove(original.pid)
        open(replacement(), on: backend)
        try engine.refresh()

        let restored = try XCTUnwrap(engine.map.spaces.first { $0.id == saved.id })
        XCTAssertEqual(restored.rect, saved.rect)
        XCTAssertEqual(restored.foldedRect, saved.foldedRect)
        XCTAssertEqual(try backend.windows(workspace: "home"), [11])
        XCTAssertEqual(try backend.windows(workspace: "launch"), [2])
        XCTAssertTrue(backend.activations.isEmpty)
        XCTAssertTrue(engine.consumeDiagnosticEvents().contains { $0.kind == .placeRelaunched && $0.space == saved.id })
        try engine.refresh()
        XCTAssertEqual(backend.windowMoves, [11])
    }

    func testWindowedReplacementOfSharedFullscreenReusesCardBeforeLaptopFolding() throws {
        let (engine, backend) = try fixture(fullscreen: true, shared: true)
        let oldLink = try XCTUnwrap(engine.map.fullscreens.first)
        let saved = try XCTUnwrap(engine.map.spaces.first { $0.id == oldLink.spaceID })
        removeOriginal(from: backend)
        try engine.refresh()
        XCTAssertFalse(engine.map.spaces.contains { $0.id == saved.id })

        open(replacement(workspace: "home"), on: backend)
        try engine.refresh()

        let restored = try XCTUnwrap(engine.map.spaces.first { $0.id == saved.id })
        XCTAssertNil(restored.nativeWindow)
        XCTAssertEqual(restored.rect, saved.rect)
        XCTAssertEqual(restored.foldedRect, saved.foldedRect)
        XCTAssertNotEqual(restored.workspace, "home")
        XCTAssertEqual(try backend.windows(workspace: restored.workspace), [11])
        XCTAssertEqual(try backend.windows(workspace: "home"), [3])
        XCTAssertTrue(engine.map.families.isEmpty)
        XCTAssertEqual(engine.map.spaces.count, 3)
        XCTAssertEqual(backend.windowMoves, [11])
        try engine.map.validate()
    }

    func testNativeFullscreenReplacementReusesCardAndHomeUsingNativeEvidence() throws {
        let (engine, backend) = try fixture(fullscreen: true, shared: true)
        let oldLink = try XCTUnwrap(engine.map.fullscreens.first)
        let saved = try XCTUnwrap(engine.map.spaces.first { $0.id == oldLink.spaceID })
        removeOriginal(from: backend)
        // The whole update can also occur between samples.
        open(replacement(workspace: "temporary-launch", nativeSpace: "fullscreen"), on: backend)
        try engine.refresh()

        let restored = try XCTUnwrap(engine.map.spaces.first { $0.id == saved.id })
        XCTAssertEqual(restored.rect, saved.rect)
        XCTAssertEqual(restored.foldedRect, saved.foldedRect)
        XCTAssertEqual(restored.nativeWindow, replacement().identity)
        XCTAssertEqual(engine.map.fullscreens.first?.homeID, oldLink.homeID)
        XCTAssertEqual(try backend.windows(workspace: "home").sorted(), [3, 11])
        XCTAssertFalse(engine.map.spaces.contains { $0.workspace == "temporary-launch" })
        XCTAssertTrue((engine.map.fullscreenPlaces ?? []).isEmpty)
        XCTAssertTrue(engine.consumeDiagnosticEvents().contains { $0.kind == .placeRelaunched && $0.reason == "fullscreen" })
        try engine.map.validate()
    }

    func testReplacementAfterEmptyInventoryStillReturns() throws {
        let (engine, backend) = try fixture()
        backend.setWindows([])
        processes.remove(original.pid)
        try engine.refresh()
        open(replacement(), on: backend)
        try engine.refresh()
        XCTAssertEqual(try backend.windows(workspace: "home"), [11])
    }

    func testMultiwindowOldProcessDoesNotMatchItsLastClosingWindow() throws {
        let (engine, backend) = try fixture()
        open(WindowInfo(id: 12, pid: original.pid, workspace: "home", bundleID: original.bundleID), on: backend)
        try engine.refresh()
        backend.setWindows(backend.screen.windows!.filter { $0.id != 12 })
        try engine.refresh()
        removeOriginal(from: backend)
        open(replacement(), on: backend)
        try engine.refresh()
        XCTAssertEqual(try backend.windows(workspace: "launch").sorted(), [2, 11])
        XCTAssertTrue(backend.windowMoves.isEmpty)
    }

    func testRulesExpiryOtherBootsAndStillRunningOwnersTakePrecedence() throws {
        for scenario in ["ruled", "expired", "different boot", "alive", "multiple replacements"] {
            clock = Date(timeIntervalSince1970: 1_800_000_000)
            processes = [10, 20]
            let (engine, backend) = try fixture()
            removeOriginal(from: backend, processExited: scenario != "alive")
            try engine.refresh()

            var window = replacement()
            if scenario == "ruled" { window.ruled = true }
            if scenario == "expired" {
                // The interval counts sampled time: the usual poll runs throughout.
                for _ in 0..<60 {
                    clock.addTimeInterval(2)
                    try engine.refresh()
                }
            }
            if scenario == "different boot" { window.boot = "after-reboot" }
            if scenario == "multiple replacements" {
                open(WindowInfo(id: 13, pid: window.pid, workspace: window.workspace, bundleID: window.bundleID), on: backend)
            }
            open(window, on: backend)
            try engine.refresh()
            XCTAssertTrue(backend.windowMoves.isEmpty, scenario)
        }
    }

    func testRelaunchWhileTheSessionWasNotSampledStillReturns() throws {
        // A locked or sleeping Mac stops sampling; an overnight update relaunches the app meanwhile.
        let (engine, backend) = try fixture()
        clock.addTimeInterval(20 * 60 * 60)
        removeOriginal(from: backend)
        open(replacement(), on: backend)
        try engine.refresh()
        XCTAssertEqual(try backend.windows(workspace: "home"), [11])
        XCTAssertEqual(try backend.windows(workspace: "launch"), [2])
        XCTAssertTrue(engine.consumeDiagnosticEvents().contains { $0.kind == .placeRelaunched && $0.space == "home" })
    }

    func testUnsampledGapStillLetsAnEarlierExpiryStand() throws {
        let (engine, backend) = try fixture()
        removeOriginal(from: backend)
        // 82 sampled seconds leave the card alive; the unsampled gap still has to count for a few seconds.
        for _ in 0..<41 {
            clock.addTimeInterval(2)
            try engine.refresh()
        }
        clock.addTimeInterval(20 * 60 * 60)
        open(replacement(), on: backend)
        try engine.refresh()
        XCTAssertEqual(try backend.windows(workspace: "launch").sorted(), [2, 11])
        XCTAssertTrue(backend.windowMoves.isEmpty)
    }

    func testDepartingInstanceStillAliveDefersTheReturn() throws {
        let (engine, backend) = try fixture()
        removeOriginal(from: backend, processExited: false)
        try engine.refresh()
        open(replacement(), on: backend)
        try engine.refresh()
        XCTAssertTrue(backend.windowMoves.isEmpty)

        clock.addTimeInterval(2)
        processes.remove(original.pid)
        try engine.refresh()
        XCTAssertEqual(try backend.windows(workspace: "home"), [11])
        XCTAssertEqual(backend.windowMoves, [11])
    }

    func testDepartingInstanceWindowCanOutliveTheReplacementLaunch() throws {
        // An updater keeps a progress window from the old process open while the new process starts.
        let (engine, backend) = try fixture()
        let progress = WindowInfo(id: 12, pid: original.pid, workspace: "home", bundleID: original.bundleID)
        backend.setWindows(backend.screen.windows!.filter { $0.id != original.id } + [progress])
        try engine.refresh()
        open(replacement(), on: backend)
        try engine.refresh()
        XCTAssertTrue(backend.windowMoves.isEmpty)

        // The process can be gone a sample before its last window is.
        clock.addTimeInterval(2)
        processes.remove(original.pid)
        try engine.refresh()
        XCTAssertTrue(backend.windowMoves.isEmpty)

        clock.addTimeInterval(2)
        backend.setWindows(backend.screen.windows!.filter { $0.id != progress.id })
        try engine.refresh()
        XCTAssertEqual(try backend.windows(workspace: "home"), [11])
        XCTAssertEqual(backend.windowMoves, [11])
    }

    func testReplacementShowingSeveralWindowsWhileItWaitsStaysAmbiguous() throws {
        let (engine, backend) = try fixture()
        removeOriginal(from: backend, processExited: false)
        try engine.refresh()
        let second = WindowInfo(id: 13, pid: 11, workspace: "launch", bundleID: original.bundleID)
        open(replacement(), on: backend)
        open(second, on: backend)
        try engine.refresh()

        clock.addTimeInterval(2)
        backend.setWindows(backend.screen.windows!.filter { $0.id != second.id })
        try engine.refresh()
        clock.addTimeInterval(2)
        processes.remove(original.pid)
        try engine.refresh()
        XCTAssertTrue(backend.windowMoves.isEmpty)
        XCTAssertEqual(try backend.windows(workspace: "launch").sorted(), [2, 11])
    }

    func testDepartingInstanceShowingSeveralWindowsGivesItsCardUp() throws {
        let (engine, backend) = try fixture()
        open(replacement(), on: backend)
        let extra = WindowInfo(id: 12, pid: original.pid, workspace: "launch", bundleID: original.bundleID)
        open(extra, on: backend)
        try engine.refresh()

        clock.addTimeInterval(2)
        removeOriginal(from: backend)
        backend.setWindows(backend.screen.windows!.filter { $0.id != extra.id })
        try engine.refresh()
        XCTAssertTrue(backend.windowMoves.isEmpty)
        XCTAssertEqual(try backend.windows(workspace: "launch").sorted(), [2, 11])
    }

    func testFailedAutomaticRestoreDoesNotBlockTheReturn() throws {
        let (engine, backend) = try fixture(homeTemplate: true)
        engine.placeRestoreDeadline = clock.addingTimeInterval(300)
        removeOriginal(from: backend, processExited: false)
        try engine.refresh()
        backend.failWindow = 11
        open(replacement(), on: backend)
        try engine.refresh()
        XCTAssertEqual(try backend.windows(workspace: "launch").sorted(), [2, 11])

        backend.failWindow = nil
        clock.addTimeInterval(2)
        processes.remove(original.pid)
        try engine.refresh()
        XCTAssertEqual(try backend.windows(workspace: "home"), [11])
        XCTAssertTrue(engine.consumeDiagnosticEvents().contains { $0.kind == .placeRelaunched && $0.space == "home" })
    }

    func testFullscreenReplacementDuringOverlapKeepsItsCardWithoutClaimingAReturn() throws {
        let (engine, backend) = try fixture(fullscreen: true, shared: true)
        removeOriginal(from: backend, processExited: false)
        try engine.refresh()
        var window = replacement(nativeSpace: "fullscreen")
        window.nativeFullscreen = true
        open(window, on: backend)
        try engine.refresh()
        let link = try XCTUnwrap(engine.map.fullscreens.first { $0.identity == window.identity })
        XCTAssertEqual(link.homeID, "launch")

        clock.addTimeInterval(2)
        processes.remove(original.pid)
        try engine.refresh()
        XCTAssertEqual(engine.map.fullscreens.first { $0.identity == window.identity }?.spaceID, link.spaceID)
        XCTAssertFalse(engine.consumeDiagnosticEvents().contains { $0.kind == .placeRelaunched })
        XCTAssertTrue(backend.windowMoves.isEmpty)
        try engine.map.validate()
    }

    func testSetupAppliedWhileTheReplacementWaitedKeepsItsPlace() throws {
        let (engine, backend) = try fixture()
        removeOriginal(from: backend, processExited: false)
        try engine.refresh()
        open(replacement(), on: backend)
        try engine.refresh()
        let launch = try XCTUnwrap(engine.map.spaces.first { $0.id == "launch" })
        let setup = Setup(name: "Trabajo", spaces: [SetupSpace(spaceID: launch.id, name: launch.name, rect: launch.rect,
            preferredRole: launch.preferredRole, workspace: launch.workspace, template: PlaceTemplate(tree: TemplateNode(orientation: "h", layout: "tiles", children: [
                TemplateNode(weight: 1, slot: TemplateSlot(bundleID: original.bundleID, ordinal: 0))
            ]), capturedAt: clock))])
        _ = try engine.applySetup(setup)

        clock.addTimeInterval(2)
        processes.remove(original.pid)
        try engine.refresh()
        XCTAssertEqual(try backend.windows(workspace: "launch").sorted(), [2, 11])
        XCTAssertFalse(backend.windowMoves.contains(11))
        XCTAssertFalse(engine.consumeDiagnosticEvents().contains { $0.kind == .placeRelaunched })
    }

    func testDepartingInstanceThatNeverExitsExpiresWithoutAMove() throws {
        let (engine, backend) = try fixture()
        removeOriginal(from: backend, processExited: false)
        try engine.refresh()
        open(replacement(), on: backend)
        for _ in 0..<50 {
            clock.addTimeInterval(2)
            try engine.refresh()
        }
        processes.remove(original.pid)
        try engine.refresh()
        XCTAssertTrue(backend.windowMoves.isEmpty)
        XCTAssertEqual(try backend.windows(workspace: "launch").sorted(), [2, 11])
    }

    func testEarlierPopupNoLongerExcludesTheApp() throws {
        let (engine, backend) = try fixture()
        let popup = WindowInfo(id: 12, pid: original.pid, workspace: "home", floating: true, bundleID: original.bundleID)
        open(popup, on: backend)
        try engine.refresh()
        backend.setWindows(backend.screen.windows!.filter { $0.id != popup.id })
        for _ in 0..<50 {
            clock.addTimeInterval(2)
            try engine.refresh()
        }
        removeOriginal(from: backend)
        open(replacement(), on: backend)
        try engine.refresh()
        XCTAssertEqual(try backend.windows(workspace: "home"), [11])
        XCTAssertEqual(backend.windowMoves, [11])
    }

    func testFailedMoveDoesNotCreateACardOrRetryAgainstTheSameWindow() throws {
        let (engine, backend) = try fixture(fullscreen: true, shared: true)
        let cardID = try XCTUnwrap(engine.map.fullscreens.first?.spaceID)
        removeOriginal(from: backend)
        open(replacement(), on: backend)
        backend.failWindow = 11
        try engine.refresh()
        XCTAssertFalse(engine.map.spaces.contains { $0.id == cardID })
        XCTAssertTrue(engine.consumeDiagnosticEvents().contains { $0.kind == .placeRelaunchFailed })
        backend.failWindow = nil
        try engine.refresh()
        XCTAssertEqual(backend.windowMoves, [11])
        XCTAssertEqual(try backend.windows(workspace: "launch").sorted(), [2, 11])
    }
}
