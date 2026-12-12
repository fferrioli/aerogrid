@testable import AppBundle
import Common
import CoreGraphics
import PrivateApi
import XCTest

private final class GridStatusTestApp: AbstractApp {
    let pid: Int32 = 123
    let rawAppBundleId: String? = "test.other-app"
    let name: String? = "Other Application"
    let execPath: String? = nil
    let bundlePath: String? = nil

    @MainActor func getFocusedWindow(_ cm: CancellationMode) -> Window? { nil }
}

private final class GridStatusTestWindow: Window {
    override func getTitle(_ cm: CancellationMode) async throws -> String { "" }
}

@MainActor final class GridLayoutCommandTest: XCTestCase {
    func testDockSwipeTargetsBothPhasesAtTheRequestedDisplayWithoutPosting() throws {
        for point in [CGPoint(x: 2560, y: 720), CGPoint(x: -860, y: 1993)] {
            for ended in [false, true] {
                let event = try XCTUnwrap(AeroGridCreateSpaceSwipe(point, 1, ended))
                XCTAssertEqual(event.location, point)
                XCTAssertEqual(event.getIntegerValueField(try XCTUnwrap(CGEventField(rawValue: 132))), ended ? 4 : 1)
            }
        }
    }
    override func setUp() async throws { setUpWorkspacesForTests() }
    private func execute(_ args: [String]) async -> CmdIoImpl {
        let io = CmdIoImpl(stdin: .emptyStdin)
        _ = await parseCommand(args).cmdOrDie.run(.defaultEnv, io)
        return io
    }
    func testPinnedFloatRoundTripAndReturnToTiling() async throws {
        let ws = focus.workspace
        let w = TestWindow.new(id: 42, parent: ws.rootTilingContainer)
        let original = await execute(["grid-layout", "snapshot"])
        let json = original.stdout.joined()
        var snapshot = try JSONDecoder().decode(GridLayoutSnapshot.self, from: Data(json.utf8))
        snapshot.tree.children = []
        snapshot.floating = [GridFloat(id: 42, pid: w.app.pid, x: 0.1, y: 0.2, width: 0.4, height: 0.5, pinned: true)]
        let pin = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        let result = await execute(["grid-layout", "--data", pin, "restore"])
        XCTAssertTrue(result.stderr.isEmpty)
        XCTAssertTrue(w.gridPinned && w.isFloating)
        let current = await execute(["grid-layout", "snapshot"])
        let saved = try JSONDecoder().decode(GridLayoutSnapshot.self, from: Data(current.stdout.joined().utf8))
        XCTAssertEqual(saved.floating.first?.pinned, true)
        let restored = await execute(["grid-layout", "--data", json, "restore"])
        XCTAssertTrue(restored.stderr.isEmpty)
        XCTAssertFalse(w.isFloating)
        XCTAssertFalse(w.gridPinned)
    }

    func testManagementStatusRemainsReadOnlyWhileDisabled() async throws {
        let previous = TrayMenuModel.shared.isEnabled
        defer { TrayMenuModel.shared.isEnabled = previous }
        let ws = Workspace.get(byName:name)
        let window = TestWindow.new(id:77,parent:ws.rootTilingContainer)
        TrayMenuModel.shared.isEnabled = false
        let result = await execute(["grid-layout","management-status"])
        XCTAssertTrue(result.stderr.isEmpty)
        let status = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(result.stdout.joined().utf8)) as? [String:Bool])
        XCTAssertEqual(status["enabled"],false); XCTAssertEqual(status["ready"],true)
        XCTAssertFalse(TrayMenuModel.shared.isEnabled)
        XCTAssertTrue(window.nodeWorkspace === ws)
        XCTAssertNil(RunSessionGuard.isServerEnabled)
    }
    func testBackendMenuIsOwnedOnlyByAeroGridBundles() {
        XCTAssertTrue(gridOwnsBackendUI(bundleIdentifier:"local.AeroGrid.Backend"))
        XCTAssertTrue(gridOwnsBackendUI(bundleIdentifier:"local.AeroGrid.Backend.debug"))
        XCTAssertFalse(gridOwnsBackendUI(bundleIdentifier:"bobko.aerospace"))
        XCTAssertFalse(gridOwnsBackendUI(bundleIdentifier:nil))
    }
    func testPlacementStatusExtensionIncludesEmptyWorkspacesOnlyOnRequest() async throws {
        let empty = Workspace.get(byName: "diagnostic-empty")
        let ws = Workspace.get(byName: name)
        let window = TestWindow.new(id: 77, parent: ws.rootTilingContainer)
        func read(_ args: [String]) async throws -> [String: Any] {
            let result = await execute(args)
            XCTAssertTrue(result.stderr.isEmpty)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.stdout.joined().utf8)) as? [String: Any])
        }
        let ordinary = try await read(["grid-layout", "status"])
        XCTAssertEqual(ordinary["extensionVersion"] as? Int, 3)
        XCTAssertNil(ordinary["placementDiagnostics"])
        let status = try await read(["grid-layout", "--data", "diagnostics", "status"])
        let report = try XCTUnwrap(status["placementDiagnostics"] as? [String: Any])
        let workspaces = try XCTUnwrap(report["workspaces"] as? [[String: Any]])
        XCTAssertTrue(workspaces.contains { $0["name"] as? String == empty.name })
        let windows = try XCTUnwrap(report["windows"] as? [String: [String: Any]])
        XCTAssertEqual(windows[String(window.windowId)]?["source"] as? String, "windowTree")
        XCTAssertTrue(window.nodeWorkspace === ws)
    }

    func testDiagnosticGeometryAndMembershipRequireMatchingWindowServerOwner() throws {
        let rect = CGRect(x: -200, y: 100, width: 300, height: 400)
        let entry: [String: Any] = [
            kCGWindowNumber as String: NSNumber(value: 77), kCGWindowOwnerPID as String: NSNumber(value: 123),
            kCGWindowBounds as String: rect.dictionaryRepresentation, kCGWindowIsOnscreen as String: false,
        ]
        let row = try XCTUnwrap(GridServerWindow(entry, includeGeometry: true))
        let placement = gridWindowPlacement(serverWindow: row, pid: 123, spaceIDs: [5, 3], deferred: false)
        XCTAssertEqual(placement["frame"] as? [String: Double], ["x": -200, "y": 100, "width": 300, "height": 400])
        XCTAssertEqual(placement["onScreen"] as? Bool, false)
        XCTAssertEqual(placement["nativeSpaceIDs"] as? [UInt64], [3, 5])
        let reusedNumber = gridWindowPlacement(serverWindow: row, pid: 124, spaceIDs: [3], deferred: true)
        XCTAssertEqual(reusedNumber as? [String: String], ["source": "retainedHome", "ownerEvidence": "mismatched"])
        let unknownMembership = gridWindowPlacement(serverWindow: row, pid: 123, spaceIDs: [], deferred: false)
        XCTAssertNil(unknownMembership["nativeSpaceIDs"])
        XCTAssertNil(gridDiagnosticFrame(.zero))
        XCTAssertNil(gridDiagnosticFrame(.infinite))
    }
    func testNativeCatalogDoesNotGuessPhysicalMonitorForSharedSpaces() throws {
        let shared = GridNativeDisplay(id: "Main", current: 3, spaces: [(3, 0), (6, 4)])
        let report = try XCTUnwrap(gridDiagnosticNativeCatalog([shared], monitorsByID: ["a": 1], physicalDisplayCount: 2).first)
        XCTAssertNil(report["monitor"])
        XCTAssertEqual((report["spaces"] as? [[String: Any]])?.count, 2)
        XCTAssertEqual(gridDiagnosticNativeCatalog([shared], monitorsByID: ["a": 1], physicalDisplayCount: 1).first?["monitor"] as? Int, 1)
        let separate = GridNativeDisplay(id: "B", current: 3, spaces: [(3, 0)])
        XCTAssertEqual(gridDiagnosticNativeCatalog([separate], monitorsByID: ["a": 1, "b": 2], physicalDisplayCount: 2).first?["monitor"] as? Int, 2)
    }

    func testDirectFocusOnlySkipsInterveningSpaces() {
        var display = GridNativeDisplay(id: "display", current: 3, spaces: [(9, 0), (3, 4), (8, 4), (2, 4)])
        XCTAssertTrue(gridHasInterveningSpace(display, destination: 2))
        XCTAssertFalse(gridHasInterveningSpace(display, destination: 8))
        XCTAssertFalse(gridHasInterveningSpace(display, destination: 3))
        XCTAssertFalse(gridHasInterveningSpace(display, destination: 99))
        display.current = 2
        XCTAssertTrue(gridHasInterveningSpace(display, destination: 3))
    }
    func testDirectFocusRequiresExactWindowAndIndependentDisplayEvidence() {
        let display = GridNativeDisplay(id: "external", current: 8, spaces: [(3, 0), (6, 4), (8, 4)])
        func canFocus(_ destination: UInt64, _ spaces: [UInt64], nativeCount: Int = 2) -> Bool {
            gridCanFocusTarget(display, destination: destination, windowSpaces: spaces,
                               monitorCount: 2, nativeDisplayCount: nativeCount)
        }
        XCTAssertTrue(canFocus(3, [3]))
        XCTAssertTrue(canFocus(6, [6]))
        XCTAssertFalse(canFocus(8, [8]))
        XCTAssertFalse(canFocus(3, [31]))
        XCTAssertFalse(canFocus(3, [3, 31]))
        XCTAssertFalse(canFocus(3, []))
        XCTAssertFalse(canFocus(3, [3], nativeCount: 1))
        XCTAssertFalse(canFocus(31, [31]))
    }

    func testNormalAndNativeTargetsInSharedWorkspaceAreIndependent() async throws {
        let ws = Workspace.get(byName: name)
        let full = TestWindow.new(id: 1, parent: ws.rootTilingContainer)
        let normal = TestWindow.new(id: 2, parent: ws.rootTilingContainer)
        full.bind(to: ws.macOsNativeFullscreenWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        _ = ws.focusWorkspace()
        let monitor = ws.workspaceMonitor.monitorId_oneBased!
        let normalResult = await execute(["grid-layout", "--data", "{\"monitor\":\(monitor)}", "activate-target"])
        XCTAssertTrue(normalResult.stderr.isEmpty)
        XCTAssertEqual(focus.windowOrNil?.windowId, normal.windowId)
        let nativeResult = await execute(["grid-layout", "--data", "{\"monitor\":\(monitor),\"window\":1}", "activate-target"])
        XCTAssertTrue(nativeResult.stderr.isEmpty)
        XCTAssertEqual(focus.windowOrNil?.windowId, full.windowId)
        XCTAssertTrue(full.parent is MacosFullscreenWindowsContainer)
        XCTAssertTrue(normal.parent is TilingContainer)
    }
    func testInvalidNativeTargetDoesNotFallBackToAnotherWindow() async {
        let ws = Workspace.get(byName: name)
        TestWindow.new(id: 2, parent: ws.rootTilingContainer)
        _ = ws.focusWorkspace()
        let monitor = ws.workspaceMonitor.monitorId_oneBased!
        let result = await execute(["grid-layout", "--data", "{\"monitor\":\(monitor),\"window\":999}", "activate-target"])
        XCTAssertFalse(result.stderr.isEmpty)
        XCTAssertEqual(focus.windowOrNil?.windowId, 2)
    }
    private func exactFullscreenTarget(_ operation: String, workspace: Workspace, window: Window,
                                       owned: Bool = true, evidence: GridNativeSpaceKind) async throws -> CmdIoImpl {
        let monitor = try XCTUnwrap(workspace.workspaceMonitor.monitorId_oneBased)
        let command = try XCTUnwrap(parseCommand(["grid-layout", "--workspace", workspace.name,
            "--data", "{\"monitor\":\(monitor),\"window\":\(window.windowId)}", operation]).cmdOrNil as? GridLayoutCommand)
        let io = CmdIoImpl(stdin: .emptyStdin)
        _ = await command.run(.defaultEnv, io, ownsBackendUI: owned, nativeSpaceKind: { id in
            XCTAssertEqual(id, window.windowId)
            return evidence
        })
        return io
    }

    func testExactFullscreenTargetRepairsOnlyOnActivationWhenNativeEvidenceDisagrees() async throws {
        let ws = Workspace.get(byName: "restored-fullscreen-target")
        let normal = TestWindow.new(id: 2, parent: ws.rootTilingContainer)
        let fullscreen = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer)
        _ = normal.focusWindow()
        let check = try await exactFullscreenTarget("check-target", workspace: ws, window: fullscreen, evidence: .fullscreen)
        XCTAssertTrue(check.stderr.isEmpty, check.stderr.joined())
        XCTAssertTrue(fullscreen.parent === ws.floatingWindowsContainer)
        XCTAssertEqual(fullscreen.layoutReason, .standard)
        XCTAssertTrue(focus.windowOrNil === normal)

        let activation = try await exactFullscreenTarget("activate-target", workspace: ws, window: fullscreen, evidence: .fullscreen)
        XCTAssertTrue(activation.stderr.isEmpty, activation.stderr.joined())
        XCTAssertTrue(fullscreen.parent === ws.macOsNativeFullscreenWindowsContainer)
        XCTAssertEqual(fullscreen.layoutReason, .macos(prevParentKind: .floatingWindowsContainer))
        XCTAssertTrue(focus.windowOrNil === fullscreen)
        XCTAssertTrue(normal.parent === ws.rootTilingContainer)
    }

    func testExactFullscreenTargetKeepsRememberedTilingWhenCacheMadeWindowFloat() async throws {
        let ws = Workspace.get(byName: "cached-fullscreen-target")
        let fullscreen = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer)
        fullscreen.layoutReason = .macos(prevParentKind: .tilingContainer)
        let check = try await exactFullscreenTarget("check-target", workspace: ws, window: fullscreen, evidence: .fullscreen)
        XCTAssertTrue(check.stderr.isEmpty, check.stderr.joined())
        XCTAssertTrue(fullscreen.parent === ws.floatingWindowsContainer)

        let activation = try await exactFullscreenTarget("activate-target", workspace: ws, window: fullscreen, evidence: .fullscreen)
        XCTAssertTrue(activation.stderr.isEmpty, activation.stderr.joined())
        XCTAssertTrue(fullscreen.parent === ws.macOsNativeFullscreenWindowsContainer)
        XCTAssertEqual(fullscreen.layoutReason, .macos(prevParentKind: .tilingContainer))
    }

    func testExactFullscreenTargetRejectsNormalUnknownHiddenAndWrongWorkspace() async throws {
        let ws = Workspace.get(byName: "rejected-fullscreen-target")
        let other = Workspace.get(byName: "other-fullscreen-target")
        let tiled = TestWindow.new(id: 1, parent: ws.rootTilingContainer)
        let hidden = TestWindow.new(id: 2, parent: ws.macOsNativeHiddenAppsWindowsContainer)
        let cases: [(Workspace, Window, Bool, GridNativeSpaceKind)] = [
            (ws, tiled, true, .normal), (ws, tiled, true, .unknown), (ws, tiled, false, .fullscreen),
            (ws, hidden, true, .fullscreen), (other, tiled, true, .fullscreen),
        ]
        for (destination, window, owned, evidence) in cases {
            let result = try await exactFullscreenTarget("activate-target", workspace: destination, window: window, owned: owned, evidence: evidence)
            XCTAssertEqual(result.stderr.joined(), "Fullscreen window no longer exists in this space")
        }
        XCTAssertTrue(tiled.parent === ws.rootTilingContainer)
        XCTAssertTrue(hidden.parent === ws.macOsNativeHiddenAppsWindowsContainer)
        XCTAssertTrue(ws.macOsNativeFullscreenWindowsContainer.children.isEmpty)
    }
    func testVerifiedMoveRejectsOwnerMismatchAndNativeFullscreen() async throws {
        let ws = Workspace.get(byName: name)
        let window = TestWindow.new(id: 1, parent: ws.rootTilingContainer)
        _ = ws.focusWorkspace()
        let snapshot = await execute(["grid-layout", "snapshot"])
        let saved = try JSONDecoder().decode(GridLayoutSnapshot.self, from: Data(snapshot.stdout.joined().utf8))
        func identity(_ pid: Int32) throws -> String {
            String(decoding: try JSONEncoder().encode(GridMoveIdentity(id: 1, pid: pid, boot: saved.boot)), as: UTF8.self)
        }
        let wrongOwner = await execute(["grid-layout", "--workspace", "grid-owner-check", "--data", try identity(window.app.pid + 1), "move-window"])
        XCTAssertFalse(wrongOwner.stderr.isEmpty)
        XCTAssertTrue(window.nodeWorkspace === ws)
        window.bind(to: ws.macOsNativeFullscreenWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        let native = await execute(["grid-layout", "--workspace", "grid-owner-check", "--data", try identity(window.app.pid), "move-window"])
        XCTAssertFalse(native.stderr.isEmpty)
        XCTAssertTrue(window.parent is MacosFullscreenWindowsContainer)
    }
    private func moveFullscreen(_ identity: GridMoveIdentity, to workspace: Workspace,
                                ownsBackendUI: Bool = true, expectedError: String? = nil,
                                nativeSpaceKind: @MainActor (UInt32) -> GridNativeSpaceKind = { gridNativeSpaceKind(windowID: $0) },
                                file: StaticString = #filePath, line: UInt = #line) async throws {
        let data = String(decoding: try JSONEncoder().encode(identity), as: UTF8.self)
        let command = try XCTUnwrap(parseCommand(["grid-layout", "--workspace", workspace.name,
            "--data", data, "move-fullscreen-window"]).cmdOrDie as? GridLayoutCommand, file: file, line: line)
        XCTAssertTrue(command.shouldResetClosedWindowsCache, file: file, line: line)
        let io = CmdIoImpl(stdin: .emptyStdin)
        let result = await command.run(.defaultEnv, io, ownsBackendUI: ownsBackendUI, nativeSpaceKind: nativeSpaceKind)
        XCTAssertEqual(result, expectedError == nil ? .succ : .fail, file: file, line: line)
        XCTAssertEqual(io.stderr.joined(), expectedError ?? "", file: file, line: line)
    }
    private func moveIdentity(_ window: Window) async throws -> GridMoveIdentity {
        let workspace = try XCTUnwrap(window.nodeWorkspace)
        let output = await execute(["grid-layout", "--workspace", workspace.name, "snapshot"])
        let saved = try JSONDecoder().decode(GridLayoutSnapshot.self, from: Data(output.stdout.joined().utf8))
        return GridMoveIdentity(id: window.windowId, pid: window.app.pid, boot: saved.boot)
    }
    func testMoveFullscreenWindowPreservesReasonOtherWindowsAndFocus() async throws {
        let source = Workspace.get(byName: "a")
        let destination = Workspace.get(byName: "b")
        let normal = TestWindow.new(id: 1, parent: source.rootTilingContainer, adaptiveWeight: 2)
        let full = TestWindow.new(id: 2, parent: source.macOsNativeFullscreenWindowsContainer)
        full.isMacosFullscreenForTest = true
        let existing = TestWindow.new(id: 3, parent: destination.macOsNativeFullscreenWindowsContainer)
        XCTAssertTrue(normal.focusWindow())
        let identity = try await moveIdentity(full)
        for reason: LayoutReason in [.macos(prevParentKind: .tilingContainer), .macos(prevParentKind: .floatingWindowsContainer)] {
            full.bind(to: source.macOsNativeFullscreenWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
            full.layoutReason = reason
            try await moveFullscreen(identity, to: destination)
            XCTAssertTrue(full.parent === destination.macOsNativeFullscreenWindowsContainer)
            XCTAssertEqual(destination.macOsNativeFullscreenWindowsContainer.children, [existing, full])
            XCTAssertTrue(source.macOsNativeFullscreenWindowsContainer.children.isEmpty)
            XCTAssertEqual(full.layoutReason, reason)
            XCTAssertTrue(full.isMacosFullscreenForTest)
            XCTAssertEqual(source.rootTilingContainer.children, [normal])
            XCTAssertEqual(normal.getWeight(.h), 2)
            XCTAssertTrue(focus.windowOrNil === normal)
            XCTAssertTrue(focus.workspace === source)
        }
    }
    func testReviewMoveFocusedFullscreenKeepsFocusedWindow() async throws {
        let source = Workspace.get(byName: "a")
        let destination = Workspace.get(byName: "b")
        let normal = TestWindow.new(id: 1, parent: source.rootTilingContainer)
        let full = TestWindow.new(id: 2, parent: source.macOsNativeFullscreenWindowsContainer)
        XCTAssertTrue(full.focusWindow())
        let identity = try await moveIdentity(full)
        let nativeFocus = TestApp.shared.focusedWindow
        try await moveFullscreen(identity, to: destination)
        XCTAssertTrue(full.parent === destination.macOsNativeFullscreenWindowsContainer)
        XCTAssertTrue(focus.windowOrNil === full, "Moving the focused fullscreen must not focus the normal window \(normal.windowId)")
        XCTAssertTrue(focus.workspace === destination)
        XCTAssertTrue(TestApp.shared.focusedWindow === nativeFocus)
    }

    private func checkStandardFullscreenMove(floating: Bool, nativeSpace: GridNativeSpaceKind,
                                             file: StaticString = #filePath, line: UInt = #line) async throws {
        let source = Workspace.get(byName: "a")
        let destination = Workspace.get(byName: "b")
        let parent: NonLeafTreeNodeObject = floating ? source.floatingWindowsContainer : source.rootTilingContainer
        let window = TestWindow.new(id: 1, parent: parent, adaptiveWeight: 2)
        let normal = TestWindow.new(id: 2, parent: source.rootTilingContainer)
        let existing = TestWindow.new(id: 3, parent: destination.macOsNativeFullscreenWindowsContainer)
        XCTAssertTrue(normal.focusWindow(), file: file, line: line)
        let identity = try await moveIdentity(window)
        let recent = parent.mostRecentChild
        var queries = 0
        try await moveFullscreen(identity, to: destination,
            expectedError: nativeSpace == .fullscreen ? nil : "Window is not in native fullscreen",
            nativeSpaceKind: { id in
                XCTAssertEqual(id, window.windowId, file: file, line: line)
                queries += 1
                return nativeSpace
            }, file: file, line: line)
        XCTAssertEqual(queries, 1, file: file, line: line)
        if nativeSpace == .fullscreen {
            XCTAssertTrue(window.parent === destination.macOsNativeFullscreenWindowsContainer, file: file, line: line)
            XCTAssertEqual(destination.macOsNativeFullscreenWindowsContainer.children, [existing, window], file: file, line: line)
            XCTAssertEqual(window.layoutReason, .macos(prevParentKind: floating ? .floatingWindowsContainer : .tilingContainer), file: file, line: line)
        } else {
            XCTAssertTrue(window.parent === parent, file: file, line: line)
            XCTAssertTrue(parent.mostRecentChild === recent, file: file, line: line)
            XCTAssertEqual(window.layoutReason, .standard, file: file, line: line)
            if !floating { XCTAssertEqual(window.getWeight(.h), 2, file: file, line: line) }
            XCTAssertEqual(destination.macOsNativeFullscreenWindowsContainer.children, [existing], file: file, line: line)
        }
        XCTAssertTrue(focus.windowOrNil === normal, file: file, line: line)
        XCTAssertTrue(focus.workspace === source, file: file, line: line)
    }

    func testMoveStandardTiledWindowWithFullscreenEvidence() async throws {
        try await checkStandardFullscreenMove(floating: false, nativeSpace: .fullscreen)
    }

    func testMoveStandardFloatingWindowWithFullscreenEvidence() async throws {
        try await checkStandardFullscreenMove(floating: true, nativeSpace: .fullscreen)
    }

    func testMoveStandardTiledWindowWithNormalEvidenceRejectsWithoutMutation() async throws {
        try await checkStandardFullscreenMove(floating: false, nativeSpace: .normal)
    }

    func testMoveStandardFloatingWindowWithNormalEvidenceRejectsWithoutMutation() async throws {
        try await checkStandardFullscreenMove(floating: true, nativeSpace: .normal)
    }

    func testMoveStandardTiledWindowWithUnknownEvidenceRejectsWithoutMutation() async throws {
        try await checkStandardFullscreenMove(floating: false, nativeSpace: .unknown)
    }

    func testMoveStandardFloatingWindowWithUnknownEvidenceRejectsWithoutMutation() async throws {
        try await checkStandardFullscreenMove(floating: true, nativeSpace: .unknown)
    }

    func testMoveFullscreenWindowRejectsHiddenAndNonstandardWithoutQueryingEvidence() async throws {
        let source = Workspace.get(byName: "a")
        let destination = Workspace.get(byName: "b")
        let hidden = TestWindow.new(id: 1, parent: source.macOsNativeHiddenAppsWindowsContainer)
        let nonstandard = TestWindow.new(id: 2, parent: source.rootTilingContainer, adaptiveWeight: 2)
        nonstandard.layoutReason = .macos(prevParentKind: .tilingContainer)
        XCTAssertTrue(nonstandard.focusWindow())
        for window in [hidden, nonstandard] {
            let parent = window.parent
            let reason = window.layoutReason
            try await moveFullscreen(moveIdentity(window), to: destination,
                expectedError: "Window is not in native fullscreen", nativeSpaceKind: { _ in
                    XCTFail("Ineligible window queried native evidence")
                    return .fullscreen
                })
            XCTAssertTrue(window.parent === parent)
            XCTAssertEqual(window.layoutReason, reason)
            XCTAssertTrue(destination.allLeafWindowsRecursive.isEmpty)
            XCTAssertTrue(focus.windowOrNil === nonstandard)
            XCTAssertTrue(focus.workspace === source)
        }
        XCTAssertEqual(nonstandard.getWeight(.h), 2)
    }

    func testMoveFullscreenWindowRejectsChangedIdentityWithoutMutation() async throws {
        let source = Workspace.get(byName: "a")
        let destination = Workspace.get(byName: "b")
        let full = TestWindow.new(id: 1, parent: source.macOsNativeFullscreenWindowsContainer)
        full.layoutReason = .macos(prevParentKind: .floatingWindowsContainer)
        XCTAssertTrue(full.focusWindow())
        let identity = try await moveIdentity(full)
        let invalid = [
            GridMoveIdentity(id: identity.id, pid: identity.pid + 1, boot: identity.boot),
            GridMoveIdentity(id: identity.id, pid: identity.pid, boot: "previous-boot"),
            GridMoveIdentity(id: 999, pid: identity.pid, boot: identity.boot),
        ]
        for request in invalid {
            try await moveFullscreen(request, to: destination, expectedError: "Window identity changed")
            XCTAssertEqual(source.macOsNativeFullscreenWindowsContainer.children, [full])
            XCTAssertTrue(destination.macOsNativeFullscreenWindowsContainer.children.isEmpty)
            XCTAssertEqual(full.layoutReason, .macos(prevParentKind: .floatingWindowsContainer))
            XCTAssertTrue(focus.windowOrNil === full)
            XCTAssertTrue(focus.workspace === source)
        }
    }
    func testMoveFullscreenWindowRejectsNormalWindowWithoutMutation() async throws {
        let source = Workspace.get(byName: "a")
        let destination = Workspace.get(byName: "b")
        let normal = TestWindow.new(id: 1, parent: source.rootTilingContainer, adaptiveWeight: 2)
        XCTAssertTrue(normal.focusWindow())
        try await moveFullscreen(moveIdentity(normal), to: destination, expectedError: "Window is not in native fullscreen")
        XCTAssertEqual(source.rootTilingContainer.children, [normal])
        XCTAssertEqual(normal.getWeight(.h), 2)
        XCTAssertEqual(normal.layoutReason, .standard)
        XCTAssertTrue(destination.allLeafWindowsRecursive.isEmpty)
        XCTAssertTrue(focus.windowOrNil === normal)
        XCTAssertTrue(focus.workspace === source)
    }
    func testMoveFullscreenWindowToCurrentWorkspaceIsUnchanged() async throws {
        let workspace = Workspace.get(byName: "a")
        let full = TestWindow.new(id: 1, parent: workspace.macOsNativeFullscreenWindowsContainer)
        full.layoutReason = .macos(prevParentKind: .tilingContainer)
        let other = TestWindow.new(id: 2, parent: workspace.macOsNativeFullscreenWindowsContainer)
        XCTAssertTrue(full.focusWindow())
        let recent = workspace.macOsNativeFullscreenWindowsContainer.mostRecentChild
        try await moveFullscreen(moveIdentity(full), to: workspace)
        XCTAssertEqual(workspace.macOsNativeFullscreenWindowsContainer.children, [full, other])
        XCTAssertTrue(workspace.macOsNativeFullscreenWindowsContainer.mostRecentChild === recent)
        XCTAssertEqual(full.layoutReason, .macos(prevParentKind: .tilingContainer))
        XCTAssertTrue(focus.windowOrNil === full)
        XCTAssertTrue(focus.workspace === workspace)
    }
    func testMoveFullscreenWindowIsUnknownForStandaloneBackend() async throws {
        XCTAssertFalse(gridOwnsBackendUI())
        let source = Workspace.get(byName: "a")
        let destination = Workspace.get(byName: "b")
        let full = TestWindow.new(id: 1, parent: source.macOsNativeFullscreenWindowsContainer)
        XCTAssertTrue(full.focusWindow())
        let identity = try await moveIdentity(full)
        try await moveFullscreen(identity, to: destination, ownsBackendUI: false,
            expectedError: "Unknown grid-layout operation")
        let data = String(decoding: try JSONEncoder().encode(identity), as: UTF8.self)
        let result = await execute(["grid-layout", "--workspace", destination.name, "--data", data, "move-fullscreen-window"])
        XCTAssertEqual(result.stderr.joined(), "Unknown grid-layout operation")
        XCTAssertTrue(full.parent === source.macOsNativeFullscreenWindowsContainer)
        XCTAssertTrue(destination.allLeafWindowsRecursive.isEmpty)
        XCTAssertTrue(focus.windowOrNil === full)
        XCTAssertTrue(focus.workspace === source)
    }
    func testNestedOrderWeightsAndFullscreenRestore() async throws {
        let ws = Workspace.get(byName: name)
        let root = ws.rootTilingContainer
        let first = TestWindow.new(id: 1, parent: root, adaptiveWeight: 2)
        let nested = TilingContainer.newVTiles(parent: root, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        TestWindow.new(id: 2, parent: nested, adaptiveWeight: 3)
        TestWindow.new(id: 3, parent: nested, adaptiveWeight: 1)
        first.isFullscreen = true
        _ = ws.focusWorkspace()
        let saved = await execute(["grid-layout", "snapshot"])
        XCTAssertTrue(saved.stderr.isEmpty)
        let json = saved.stdout.joined()
        let snapshot = try JSONDecoder().decode(GridLayoutSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snapshot.tree.children?.first?.id, 1)
        XCTAssertEqual(snapshot.tree.children?.first?.weight, 2)
        _ = await execute(["grid-layout", "compact"])
        XCTAssertEqual(ws.rootTilingContainer.layout, .accordion)
        XCTAssertEqual(ws.rootTilingContainer.children.count, 3)
        let restored = await execute(["grid-layout", "--data", json, "restore"])
        XCTAssertTrue(restored.stderr.isEmpty)
        let children = ws.rootTilingContainer.children
        XCTAssertEqual((children[0] as? Window)?.windowId, 1)
        XCTAssertEqual(children[0].getWeight(.h), 2)
        XCTAssertEqual((children[1] as? TilingContainer)?.orientation, .v)
        XCTAssertEqual(children[1].allLeafWindowsRecursive.map(\.windowId), [2,3])
        XCTAssertEqual(first.isFullscreen, true)
    }
    func testReconcileClosedAndNewWindows() async throws {
        let ws = Workspace.get(byName: name)
        TestWindow.new(id: 1, parent: ws.rootTilingContainer)
        let closing = TestWindow.new(id: 2, parent: ws.rootTilingContainer)
        _ = ws.focusWorkspace()
        let saved = await execute(["grid-layout", "snapshot"])
        closing.unbindFromParent()
        TestWindow.new(id: 3, parent: ws.rootTilingContainer)
        _ = await execute(["grid-layout", "--data", saved.stdout.joined(), "restore"])
        XCTAssertEqual(ws.rootTilingContainer.allLeafWindowsRecursive.map(\.windowId), [1,3])
    }
    func testExplicitGroupsSurviveNormalizationWithoutRotationOrFlattening() async throws {
        let ws = Workspace.get(byName: name)
        let group = TilingContainer.newHTiles(parent: ws.rootTilingContainer, adaptiveWeight: 2, index: INDEX_BIND_LAST)
        TestWindow.new(id: 1, parent: group, adaptiveWeight: 3)
        let stack = TilingContainer(parent: ws.rootTilingContainer, adaptiveWeight: 1, .h, .accordion, index: INDEX_BIND_LAST)
        TestWindow.new(id: 2, parent: stack, adaptiveWeight: 2)
        let closing = TestWindow.new(id: 3, parent: stack, adaptiveWeight: 1)
        _ = ws.focusWorkspace()
        let saved = await execute(["grid-layout", "snapshot"])
        _ = await execute(["grid-layout", "--data", saved.stdout.joined(), "restore"])
        config.enableNormalizationFlattenContainers = true
        config.enableNormalizationOppositeOrientationForNestedContainers = true
        ws.normalizeContainers()
        let children = ws.rootTilingContainer.children
        XCTAssertEqual(children.count, 2)
        XCTAssertEqual((children[0] as? TilingContainer)?.orientation, .h)
        XCTAssertEqual(children[0].getWeight(.h), 2)
        XCTAssertEqual((children[1] as? TilingContainer)?.orientation, .h)
        XCTAssertEqual((children[1] as? TilingContainer)?.layout, .accordion)
        closing.unbindFromParent()
        ws.normalizeContainers()
        XCTAssertTrue(ws.rootTilingContainer.children[1] is TilingContainer)
        XCTAssertEqual(ws.rootTilingContainer.allLeafWindowsRecursive.map(\.windowId), [1, 2])
    }
    func testRestoredNestedGroupsRetainProportionsWhenAllocatedDifferentWidths() async throws {
        let ws = Workspace.get(byName: name)
        let group = TilingContainer.newHTiles(parent: ws.rootTilingContainer, adaptiveWeight: 2, index: INDEX_BIND_LAST)
        let first = TestWindow.new(id: 1, parent: group, adaptiveWeight: 3)
        let second = TestWindow.new(id: 2, parent: group, adaptiveWeight: 1)
        let sibling = TestWindow.new(id: 3, parent: ws.rootTilingContainer, adaptiveWeight: 1)
        _ = ws.focusWorkspace()
        let saved = await execute(["grid-layout", "snapshot"])
        _ = await execute(["grid-layout", "--data", saved.stdout.joined(), "restore"])
        config.enableNormalizationOppositeOrientationForNestedContainers = true
        config.enableNormalizationFlattenContainers = true
        ws.normalizeContainers()
        try await ws.layoutWorkspace()
        XCTAssertEqual(first.hWeight / second.hWeight, 3, accuracy: 0.0001)
        let restored = ws.rootTilingContainer.children[0] as! TilingContainer
        XCTAssertEqual(restored.hWeight / sibling.hWeight, 2, accuracy: 0.0001)
        let stableWeights = [first.hWeight, second.hWeight, sibling.hWeight]
        for _ in 0..<3 { try await ws.layoutWorkspace() }
        XCTAssertEqual([first.hWeight, second.hWeight, sibling.hWeight], stableWeights)
        let oldWidth = try await first.getAxRect(.nonCancellable)!.width
        restored.setWeight(.h, 1)
        sibling.setWeight(.h, 3)
        try await ws.layoutWorkspace()
        XCTAssertEqual(first.hWeight / second.hWeight, 3, accuracy: 0.0001)
        XCTAssertEqual(restored.hWeight / sibling.hWeight, 1.0 / 3, accuracy: 0.0001)
        let newWidth = try await first.getAxRect(.nonCancellable)!.width
        XCTAssertLessThan(newWidth, oldWidth)
    }
    func testFloatingSnapshotUsesUnhiddenGeometryInsteadOfCornerEmulation() async throws {
        let ws = Workspace.get(byName: name)
        let rect = ws.workspaceMonitor.visibleRect
        let window = TestWindow.new(id: 1, parent: ws.floatingWindowsContainer,
            rect: Rect(topLeftX: rect.maxX - 1, topLeftY: rect.maxY, width: 300, height: 200))
        window.gridSnapshotRect = Rect(topLeftX: rect.minX + rect.width * 0.2,
            topLeftY: rect.minY + rect.height * 0.3, width: 300, height: 200)
        _ = ws.focusWorkspace()
        let output = await execute(["grid-layout", "snapshot"])
        let snapshot = try JSONDecoder().decode(GridLayoutSnapshot.self, from: Data(output.stdout.joined().utf8))
        XCTAssertEqual(snapshot.floating.first!.x, 0.2, accuracy: 0.0001)
        XCTAssertEqual(snapshot.floating.first!.y, 0.3, accuracy: 0.0001)
    }
    func testUnhiddenFloatingGeometryClampsOnTheCurrentDisplay() {
        let workspace = Rect(topLeftX: -1710, topLeftY: 100, width: 1710, height: 1000)
        let frame = gridUnhiddenFloatingRect(position: CGPoint(x: 0.9, y: -0.2),
            size: CGSize(width: 600, height: 400), workspace: workspace)
        XCTAssertEqual(frame.topLeftX, -600)
        XCTAssertEqual(frame.topLeftY, 100)
        XCTAssertEqual(frame.width, 600)
        XCTAssertEqual(frame.height, 400)
    }
    func testInvalidSnapshotDoesNotMutateTree() async {
        let ws = Workspace.get(byName: name)
        TestWindow.new(id: 1, parent: ws.rootTilingContainer)
        _ = ws.focusWorkspace()
        let result = await execute(["grid-layout", "--data", "{\"version\":99}", "restore"])
        XCTAssertFalse(result.stderr.isEmpty)
        XCTAssertEqual(ws.rootTilingContainer.allLeafWindowsRecursive.map(\.windowId), [1])
    }
    func testExpiredBootDoesNotBindReusedWindowID() async throws {
        let ws = Workspace.get(byName: name)
        TestWindow.new(id: 1, parent: ws.rootTilingContainer)
        _ = ws.focusWorkspace()
        let saved = await execute(["grid-layout", "snapshot"])
        var value = try JSONDecoder().decode(GridLayoutSnapshot.self, from: Data(saved.stdout.joined().utf8))
        value.boot = "previous-boot"
        let json = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        let result = await execute(["grid-layout", "--data", json, "restore"])
        XCTAssertTrue(result.stderr.joined().contains("expired after reboot"))
        XCTAssertEqual(ws.rootTilingContainer.allLeafWindowsRecursive.map(\.windowId), [1])
    }
    func testNativeFullscreenExitRestoresHomeTree() async {
        let ws = Workspace.get(byName: name)
        let first = TestWindow.new(id: 1, parent: ws.rootTilingContainer, adaptiveWeight: 2)
        TestWindow.new(id: 2, parent: ws.rootTilingContainer, adaptiveWeight: 1)
        await gridRememberNativeLayout(ws)
        first.bind(to: ws.macOsNativeFullscreenWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        first.bind(to: ws.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        gridRestoreAfterNativeExit(ws)
        XCTAssertEqual(ws.rootTilingContainer.allLeafWindowsRecursive.map(\.windowId), [1,2])
        XCTAssertEqual(first.getWeight(.h), 2)
    }
    func testNativeSnapshotIncludesWindowsOpenedAndMovedWhileFullscreen() async throws {
        let ws = Workspace.get(byName: name)
        let full = TestWindow.new(id: 1, parent: ws.rootTilingContainer, adaptiveWeight: 2)
        let closing = TestWindow.new(id: 2, parent: ws.rootTilingContainer)
        await gridRememberNativeLayout(ws)
        full.bind(to: ws.macOsNativeFullscreenWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        closing.unbindFromParent()
        let group = TilingContainer.newVTiles(parent: ws.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        TestWindow.new(id: 3, parent: group, adaptiveWeight: 3)
        TestWindow.new(id: 4, parent: group)
        let moved = TestWindow.new(id: 5, parent: ws.rootTilingContainer)
        _ = ws.focusWorkspace()
        func snapshot() async throws -> GridLayoutSnapshot {
            let result = await execute(["grid-layout", "snapshot"])
            XCTAssertTrue(result.stderr.isEmpty)
            return try JSONDecoder().decode(GridLayoutSnapshot.self, from: Data(result.stdout.joined().utf8))
        }
        func ids(_ node: GridLayoutNode) -> [UInt32] {
            node.id.map { [$0] } ?? (node.children ?? []).flatMap(ids)
        }
        let first = try await snapshot()
        XCTAssertEqual(ids(first.tree), [1, 3, 4, 5], "A native fullscreen cache must not hide new windows")
        let savedGroup = try XCTUnwrap(first.tree.children?.first { $0.orientation == "v" })
        XCTAssertEqual(savedGroup.children?.map(\.weight), [3, 1])
        moved.bind(to: Workspace.get(byName: "other").rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        let second = try await snapshot()
        XCTAssertEqual(ids(second.tree), [1, 3, 4], "A cached window moved elsewhere must disappear")
        full.bind(to: ws.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        gridRestoreAfterNativeExit(ws)
        XCTAssertEqual(ws.rootTilingContainer.allLeafWindowsRecursive.map(\.windowId), [1, 3, 4])
        XCTAssertEqual(full.getWeight(.h), 2)
    }
    func testClosedNativeWindowDoesNotLeaveAnExpiredSnapshot() async throws {
        let ws = Workspace.get(byName: name)
        let old = TestWindow.new(id: 1, parent: ws.rootTilingContainer)
        await gridRememberNativeLayout(ws)
        old.bind(to: ws.macOsNativeFullscreenWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        old.unbindFromParent()
        let fresh = TestWindow.new(id: 2, parent: ws.rootTilingContainer)
        _ = ws.focusWorkspace()
        let result = await execute(["grid-layout", "snapshot"])
        let saved = try JSONDecoder().decode(GridLayoutSnapshot.self, from: Data(result.stdout.joined().utf8))
        XCTAssertEqual(saved.tree.children?.first?.id, fresh.windowId)
    }
    func testNativeExitKeepsNewNestedGroupsWithoutAnInterveningSnapshot() async {
        let ws = Workspace.get(byName: name)
        let full = TestWindow.new(id: 1, parent: ws.rootTilingContainer)
        await gridRememberNativeLayout(ws)
        full.bind(to: ws.macOsNativeFullscreenWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        let group = TilingContainer.newVTiles(parent: ws.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        TestWindow.new(id: 2, parent: group, adaptiveWeight: 3)
        TestWindow.new(id: 3, parent: group)
        full.bind(to: ws.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        gridRestoreAfterNativeExit(ws)
        let restored = ws.rootTilingContainer.children.last as? TilingContainer
        XCTAssertEqual(restored?.orientation, .v)
        XCTAssertEqual(restored?.allLeafWindowsRecursive.map(\.windowId), [2, 3])
        XCTAssertEqual(restored?.children.map { $0.getWeight(.v) }, [3, 1])
    }
    func testNewNativeEntryReplacesAClosedWindowCacheWithoutAnExitHook() async throws {
        let ws = Workspace.get(byName: name)
        let old = TestWindow.new(id: 1, parent: ws.rootTilingContainer)
        await gridRememberNativeLayout(ws)
        old.bind(to: ws.macOsNativeFullscreenWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        old.unbindFromParent()
        let fresh = TestWindow.new(id: 2, parent: ws.rootTilingContainer)
        await gridRememberNativeLayout(ws)
        fresh.bind(to: ws.macOsNativeFullscreenWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        _ = ws.focusWorkspace()
        let result = await execute(["grid-layout", "snapshot"])
        let saved = try JSONDecoder().decode(GridLayoutSnapshot.self, from: Data(result.stdout.joined().utf8))
        XCTAssertEqual(saved.tree.children?.first?.id, fresh.windowId)
    }
    func testPendingEmptyDestinationSurvivesGarbageCollection() {
        let ws = Workspace.get(byName: "grid-pending-empty")
        gridPendingWorkspaces.insert(ws.name)
        Workspace.garbageCollectUnusedWorkspaces()
        XCTAssertTrue(Workspace.get(byName: ws.name) === ws)
        gridPendingWorkspaces.remove(ws.name)
    }
    func testConstraintsRecognizeAnAppClampingRequestedWidth() async throws {
        let ws = Workspace.get(byName: name)
        let w = TestWindow.new(id: 1, parent: ws.rootTilingContainer, rect: Rect(topLeftX: 0, topLeftY: 0, width: 900, height: 500))
        w.lastAppliedLayoutPhysicalRect = Rect(topLeftX: 0, topLeftY: 0, width: 500, height: 500)
        _ = ws.focusWorkspace()
        let result = await execute(["grid-layout", "constraints"])
        let values = try JSONDecoder().decode([String: Double].self, from: Data(result.stdout.joined().utf8))
        XCTAssertEqual(Array(values.values), [0], "A single asynchronous frame isn't a confirmed constraint")
    }
    func testMinimumWidthRequiresASettledRepeatedRejection() {
        var tracker = GridMinimumWidthTracker()
        let display = Rect(topLeftX: 0, topLeftY: 0, width: 1710, height: 1073)
        let request = Rect(topLeftX: 0, topLeftY: 0, width: 500, height: 500)
        let clamped = request.copy(\.width, 900)
        XCTAssertEqual(tracker.observe(identity: "boot:pid:1", requested: request, actual: clamped, display: display, now: 0), 0)
        XCTAssertEqual(tracker.observe(identity: "boot:pid:1", requested: request, actual: clamped, display: display, now: 0.5), 0)
        XCTAssertEqual(tracker.observe(identity: "boot:pid:1", requested: request, actual: clamped, display: display, now: 1.1), 900)
    }
    func testTransientOrRehostedFramesDoNotBecomeMinimumWidths() {
        var tracker = GridMinimumWidthTracker()
        let laptop = Rect(topLeftX: 0, topLeftY: 0, width: 1710, height: 1073)
        let wide = laptop.copy(\.width, 5120)
        let request = laptop.copy(\.width, 500)
        let stale = request.copy(\.width, 2560)
        XCTAssertEqual(tracker.observe(identity: "boot:pid:1", requested: request, actual: stale, display: laptop, now: 0), 0)
        XCTAssertEqual(tracker.observe(identity: "boot:pid:1", requested: request, actual: stale, display: wide, now: 2), 0)
        XCTAssertEqual(tracker.observe(identity: "boot:pid:1", requested: request, actual: request, display: wide, now: 2.1), 0)
        XCTAssertEqual(tracker.observe(identity: "boot:pid:1", requested: request, actual: stale, display: wide, now: 4), 0)
        tracker.forget(windowID: 1)
        XCTAssertEqual(tracker.observe(identity: "boot:pid:1", requested: request, actual: stale, display: wide, now: 6), 0)
    }
    func testReturningToCellFocusesNativeFullscreenDespiteNormalWindowMRU() async {
        let workspace = Workspace.get(byName: "grid-native-return-test")
        let normal = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let fullscreen = TestWindow.new(id: 2, parent: workspace.macOsNativeFullscreenWindowsContainer)
        _ = normal.focusWindow()
        XCTAssertTrue(workspace.mostRecentWindowRecursive === normal)
        let result = await execute(["grid-layout", "--workspace", workspace.name, "activate"])
        XCTAssertTrue(result.stderr.isEmpty)
        XCTAssertTrue(focus.windowOrNil === fullscreen)
    }
    func testRestartRecoveryPreservesFullscreenAndRejectsReusedIdentities() async throws {
        let current = Workspace.get(byName: "grid-restart-default")
        let normal = TestWindow.new(id: 1, parent: current.rootTilingContainer)
        let fullscreen = TestWindow.new(id: 2, parent: current.macOsNativeFullscreenWindowsContainer)
        let wrongOwner = TestWindow.new(id: 3, parent: current.rootTilingContainer)
        let expired = TestWindow.new(id: 4, parent: current.rootTilingContainer)
        _ = normal.focusWindow()
        let saved = await execute(["grid-layout", "snapshot"])
        let boot = try JSONDecoder().decode(GridLayoutSnapshot.self, from: Data(saved.stdout.joined().utf8)).boot
        let homes = [
            GridWindowHome(id: 1, pid: normal.app.pid, boot: boot, workspace: "grid-restart-home", floating: false),
            GridWindowHome(id: 2, pid: fullscreen.app.pid, boot: boot, workspace: "grid-restart-home", floating: true),
            GridWindowHome(id: 3, pid: wrongOwner.app.pid + 1, boot: boot, workspace: "grid-restart-home", floating: false),
            GridWindowHome(id: 4, pid: expired.app.pid, boot: "old-boot", workspace: "grid-restart-home", floating: false),
        ]
        let data = String(decoding: try JSONEncoder().encode(homes), as: UTF8.self)
        let result = await execute(["grid-layout", "--data", data, "recover-homes"])
        XCTAssertTrue(result.stderr.isEmpty)
        let home = Workspace.get(byName: "grid-restart-home")
        XCTAssertTrue(normal.parent === home.rootTilingContainer)
        XCTAssertTrue(fullscreen.parent === home.macOsNativeFullscreenWindowsContainer)
        XCTAssertEqual(fullscreen.layoutReason, .macos(prevParentKind: .floatingWindowsContainer))
        XCTAssertTrue(wrongOwner.visualWorkspace === current)
        XCTAssertTrue(expired.visualWorkspace === current)
    }
    func testRestartRecoveryRetainsHomeUntilFullscreenWindowBecomesVisible() async throws {
        let current = Workspace.get(byName: "grid-delayed-default")
        let known = TestWindow.new(id: 1, parent: current.rootTilingContainer)
        _ = known.focusWindow()
        let saved = await execute(["grid-layout", "snapshot"])
        let boot = try JSONDecoder().decode(GridLayoutSnapshot.self, from: Data(saved.stdout.joined().utf8)).boot
        let home = GridWindowHome(id: 99, pid: known.app.pid, boot: boot, workspace: "grid-delayed-home", floating: false)
        let data = String(decoding: try JSONEncoder().encode([home]), as: UTF8.self)
        _ = await execute(["grid-layout", "--data", data, "recover-homes"])
        let status = await execute(["grid-layout", "status"])
        let object = try JSONSerialization.jsonObject(with: Data(status.stdout.joined().utf8)) as! [String: Any]
        let homes = object["windowHomes"] as! [[String: Any]]
        XCTAssertTrue(homes.contains { ($0["id"] as? Int) == 99 && ($0["workspace"] as? String) == home.workspace })
        let fullscreen = TestWindow.new(id: 99, parent: current.macOsNativeFullscreenWindowsContainer)
        gridApplyRecoveredWindowHome(fullscreen)
        XCTAssertTrue(fullscreen.parent === Workspace.get(byName: home.workspace).macOsNativeFullscreenWindowsContainer)
    }

    private func checkStandardHomeRecovery(floating: Bool, nativeSpace: GridNativeSpaceKind,
                                           bundleIdentifier: String = "local.AeroGrid.Backend") async throws {
        let current = Workspace.get(byName: "grid-recovered-current")
        let known = TestWindow.new(id: 1, parent: current.rootTilingContainer)
        _ = known.focusWindow()
        let saved = await execute(["grid-layout", "snapshot"])
        let boot = try JSONDecoder().decode(GridLayoutSnapshot.self, from: Data(saved.stdout.joined().utf8)).boot
        let home = GridWindowHome(id: 99, pid: known.app.pid, boot: boot, workspace: "grid-recovered-home", floating: floating)
        defer { gridForgetRecoveredWindowHome(home.id) }
        let data = String(decoding: try JSONEncoder().encode([home]), as: UTF8.self)
        let result = await execute(["grid-layout", "--data", data, "recover-homes"])
        XCTAssertTrue(result.stderr.isEmpty)

        let window = TestWindow.new(id: home.id, parent: current.rootTilingContainer)
        let owned = gridOwnsBackendUI(bundleIdentifier: bundleIdentifier)
        var queries = 0
        gridApplyRecoveredWindowHome(window, ownsBackendUI: owned, nativeSpaceKind: { id in
            XCTAssertEqual(id, home.id)
            queries += 1
            return nativeSpace
        })
        let destination = Workspace.get(byName: home.workspace)
        if owned && nativeSpace == .fullscreen {
            XCTAssertTrue(window.parent === destination.macOsNativeFullscreenWindowsContainer)
            XCTAssertEqual(window.layoutReason, .macos(prevParentKind: floating ? .floatingWindowsContainer : .tilingContainer))
        } else {
            XCTAssertTrue(window.parent === (floating ? destination.floatingWindowsContainer : destination.rootTilingContainer))
            XCTAssertEqual(window.layoutReason, .standard)
        }
        XCTAssertEqual(queries, owned ? 1 : 0)

        // A consumed home cannot pull this window back on the next pass.
        window.bind(to: current.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        window.layoutReason = .standard
        gridApplyRecoveredWindowHome(window, ownsBackendUI: owned, nativeSpaceKind: { _ in
            XCTFail("Consumed home queried WindowServer")
            return .fullscreen
        })
        XCTAssertTrue(window.parent === current.rootTilingContainer)
        XCTAssertEqual(window.layoutReason, .standard)
    }

    func testRecoveredStandardTiledHomeRetainsNativeFullscreen() async throws {
        try await checkStandardHomeRecovery(floating: false, nativeSpace: .fullscreen)
    }

    func testRediscoveryPreservesTheTiledHomeBeforeClosedWindowCacheReplay() async throws {
        let current = Workspace.get(byName: "grid-rediscovery")
        let known = TestWindow.new(id: 1, parent: current.rootTilingContainer)
        _ = known.focusWindow()
        let saved = await execute(["grid-layout", "snapshot"])
        let boot = try JSONDecoder().decode(GridLayoutSnapshot.self, from: Data(saved.stdout.joined().utf8)).boot
        let home = GridWindowHome(id: 99, pid: known.app.pid, boot: boot, workspace: "grid-origin", floating: false)
        defer { gridForgetRecoveredWindowHome(home.id) }
        let data = String(decoding: try JSONEncoder().encode([home]), as: UTF8.self)
        let result = await execute(["grid-layout", "--data", data, "recover-homes"])
        XCTAssertTrue(result.stderr.isEmpty)
        let returning = TestWindow.new(id: home.id, parent: current.floatingWindowsContainer)
        XCTAssertFalse(gridReattachNativeWindow(returning, ownsBackendUI: false, nativeSpaceKind: { _ in .fullscreen }))
        XCTAssertFalse(gridReattachNativeWindow(returning, ownsBackendUI: true, nativeSpaceKind: { _ in .unknown }))
        XCTAssertTrue(gridReattachNativeWindow(returning, ownsBackendUI: true, nativeSpaceKind: { _ in .fullscreen }))
        XCTAssertTrue(returning.parent === Workspace.get(byName: home.workspace).macOsNativeFullscreenWindowsContainer)
        XCTAssertEqual(returning.layoutReason, .macos(prevParentKind: .tilingContainer))
        XCTAssertTrue(focus.windowOrNil === known)
    }

    func testRecoveredStandardFloatingHomeRetainsNativeFullscreen() async throws {
        try await checkStandardHomeRecovery(floating: true, nativeSpace: .fullscreen)
    }

    func testRecoveredStandardTiledHomeOnNormalSpace() async throws {
        try await checkStandardHomeRecovery(floating: false, nativeSpace: .normal)
    }

    func testRecoveredStandardFloatingHomeOnNormalSpace() async throws {
        try await checkStandardHomeRecovery(floating: true, nativeSpace: .normal)
    }

    func testRecoveredStandardHomeOnUnknownSpaceStaysNormal() async throws {
        try await checkStandardHomeRecovery(floating: false, nativeSpace: .unknown)
    }

    func testStandaloneRecoveredHomeDoesNotQueryWindowServer() async throws {
        try await checkStandardHomeRecovery(floating: true, nativeSpace: .fullscreen, bundleIdentifier: "bobko.aerospace")
    }

    func testStatusIncludesNativeSpaceForEveryWindow() async throws {
        let workspace = Workspace.get(byName: name)
        TestWindow.new(id: UInt32.max, parent: workspace.rootTilingContainer)
        TestWindow.new(id: UInt32.max - 1, parent: workspace.macOsNativeFullscreenWindowsContainer)
        let result = await execute(["grid-layout", "status"])
        XCTAssertTrue(result.stderr.isEmpty)
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.stdout.joined().utf8)) as? [String: Any])
        let inventory = try XCTUnwrap(value["windows"] as? [[String: Any]])
        XCTAssertEqual(inventory.count, 2)
        for window in inventory {
            XCTAssertEqual(window["nativeSpace"] as? String, "unknown", "Missing native evidence must not be inferred from the container")
        }
    }

    private func configureStatusRules(_ rules: String) {
        let parsed = parseConfig("on-window-detected = [\(rules)]")
        XCTAssertEqual(parsed.strErrors, [])
        config.onWindowDetected = parsed.config.onWindowDetected
    }

    private func statusInventory(ownsBackendUI: Bool = true) async throws -> [[String: Any]] {
        let command = try XCTUnwrap(parseCommand(["grid-layout", "status"]).cmdOrDie as? GridLayoutCommand)
        let io = CmdIoImpl(stdin: .emptyStdin)
        let result = await command.run(.defaultEnv, io, ownsBackendUI: ownsBackendUI)
        XCTAssertEqual(result, .succ)
        XCTAssertTrue(io.stderr.isEmpty)
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(io.stdout.joined().utf8)) as? [String: Any])
        return try XCTUnwrap(value["windows"] as? [[String: Any]])
    }

    func testStatusMarksOnlyAppIDMatchedWorkspaceMoveRules() async throws {
        let workspace = Workspace.get(byName: name)
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let other = GridStatusTestWindow(id: 2, GridStatusTestApp(), lastFloatingSize: nil,
            parent: workspace.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        configureStatusRules("""
            { if.app-id = 'bobko.AeroSpace.test-app', run = ['layout floating', 'move-node-to-workspace ruled'] }
            """)

        let inventory = try await statusInventory()
        XCTAssertEqual(inventory.count, 2)
        let matched = try XCTUnwrap(inventory.first { ($0["id"] as? NSNumber)?.uint32Value == 1 })
        let unmatched = try XCTUnwrap(inventory.first { ($0["id"] as? NSNumber)?.uint32Value == other.windowId })
        XCTAssertEqual(matched["ruled"] as? Bool, true)
        XCTAssertNil(unmatched["ruled"])
        XCTAssertEqual(workspace.rootTilingContainer.children.count, 2)
        XCTAssertTrue(workspace.floatingWindowsContainer.children.isEmpty)
        XCTAssertTrue(other.nodeWorkspace === workspace)
    }

    func testDiagnosticStatusIncludesBothPlacementAndOwnedRulePrecedence() async throws {
        TestWindow.new(id: 1, parent: Workspace.get(byName: name).rootTilingContainer)
        configureStatusRules("""
            { if.app-id = 'bobko.AeroSpace.test-app', run = 'move-node-to-workspace ruled' }
            """)
        let command = try XCTUnwrap(parseCommand(["grid-layout", "--data", "diagnostics", "status"]).cmdOrDie as? GridLayoutCommand)
        for ownsBackendUI in [true, false] {
            let io = CmdIoImpl(stdin: .emptyStdin)
            let result = await command.run(.defaultEnv, io, ownsBackendUI: ownsBackendUI)
            XCTAssertEqual(result, .succ)
            let value = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(io.stdout.joined().utf8)) as? [String: Any])
            let inventory = try XCTUnwrap(value["windows"] as? [[String: Any]])
            XCTAssertEqual(value["extensionVersion"] as? Int, 3)
            XCTAssertNotNil(value["placementDiagnostics"])
            XCTAssertEqual(inventory.first?["ruled"] as? Bool, ownsBackendUI ? true : nil)
        }
    }

    func testStatusDoesNotMarkRulesWithoutWorkspaceMove() async throws {
        TestWindow.new(id: 1, parent: Workspace.get(byName: name).rootTilingContainer)
        configureStatusRules("""
            { if.app-id = 'bobko.AeroSpace.test-app', run = ['layout floating'] }
            """)
        let inventory = try await statusInventory()
        XCTAssertEqual(inventory.count, 1)
        XCTAssertNil(inventory[0]["ruled"])
    }

    func testStatusConservativelyMarksTitleCondition() async throws {
        TestWindow.new(id: 1, parent: Workspace.get(byName: name).rootTilingContainer)
        configureStatusRules("""
            { if.app-id = 'bobko.AeroSpace.test-app', if.window-title-regex-substring = '^unmatched-title$',
              run = 'move-node-to-workspace ruled' }
            """)
        let inventory = try await statusInventory()
        XCTAssertEqual(inventory.count, 1)
        XCTAssertEqual(inventory[0]["ruled"] as? Bool, true)
    }

    func testStatusRespectsCaseInsensitiveAppNameCondition() async throws {
        TestWindow.new(id: 1, parent: Workspace.get(byName: name).rootTilingContainer)
        for (pattern, expected) in [("AEROSPACE.TEST-APP", true), ("other-app", false)] {
            configureStatusRules("""
                { if.app-name-regex-substring = '\(pattern)', run = 'move-node-to-workspace ruled' }
                """)
            let inventory = try await statusInventory()
            XCTAssertEqual(inventory.count, 1)
            if expected {
                XCTAssertEqual(inventory[0]["ruled"] as? Bool, true)
            } else {
                XCTAssertNil(inventory[0]["ruled"])
            }
        }
    }

    func testStatusConservativelyIgnoresWorkspaceAndStartupConditions() async throws {
        TestWindow.new(id: 1, parent: Workspace.get(byName: name).rootTilingContainer)
        configureStatusRules("""
            { if.app-id = 'bobko.AeroSpace.test-app', if.workspace = 'other-workspace',
              if.during-aerospace-startup = true, run = 'move-node-to-workspace ruled' }
            """)
        let inventory = try await statusInventory()
        XCTAssertEqual(inventory.count, 1)
        XCTAssertEqual(inventory[0]["ruled"] as? Bool, true)
    }

    func testStatusConservativelyMarksCommandConditionWithoutExecutingIt() async throws {
        let workspace = Workspace.get(byName: name)
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        configureStatusRules("""
            { if = 'move-node-to-workspace matcher-must-not-run', run = 'move-node-to-workspace ruled' }
            """)
        let inventory = try await statusInventory()
        XCTAssertEqual(inventory.count, 1)
        XCTAssertEqual(inventory[0]["ruled"] as? Bool, true)
        XCTAssertTrue(window.nodeWorkspace === workspace)
        XCTAssertFalse(Workspace.all.contains { $0.name == "matcher-must-not-run" || $0.name == "ruled" })
    }

    func testStandaloneStatusOmitsRuled() async throws {
        TestWindow.new(id: 1, parent: Workspace.get(byName: name).rootTilingContainer)
        configureStatusRules("""
            { if.app-id = 'bobko.AeroSpace.test-app', run = 'move-node-to-workspace ruled' }
            """)
        let inventory = try await statusInventory(ownsBackendUI: false)
        XCTAssertEqual(inventory.count, 1)
        XCTAssertNil(inventory[0]["ruled"])
    }

    func testDeferredActivationCannotRaiseAnotherWindowOfTheSameApp() {
        let workspace = Workspace.get(byName: "native-focus")
        let first = TestWindow.new(id: 12, parent: workspace.macOsNativeFullscreenWindowsContainer)
        let second = TestWindow.new(id: 13, parent: workspace.macOsNativeFullscreenWindowsContainer)
        let home = GridWindowHome(id: 12, pid: first.app.pid, boot: "current", workspace: workspace.name, floating: false)
        let target = GridDeferredNativeWindow(home: home, monitor: 1, appName: "Fixture", bundleID: "fixture")
        XCTAssertTrue(target.owns(first, in: workspace))
        XCTAssertFalse(target.owns(second, in: workspace))
        first.bind(to: workspace.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        XCTAssertFalse(target.owns(first, in: workspace))
    }

    func testDeferredInventoryIncludesFullscreenNativeSpace() {
        let home = GridWindowHome(id: 99, pid: 4, boot: "test", workspace: "grid-home", floating: false)
        let deferred = GridDeferredNativeWindow(home: home, monitor: 1, appName: "", bundleID: "")
        XCTAssertEqual(deferred.inventory["nativeSpace"] as? String, "fullscreen")
        XCTAssertNil(deferred.inventory["ruled"])
    }
}
