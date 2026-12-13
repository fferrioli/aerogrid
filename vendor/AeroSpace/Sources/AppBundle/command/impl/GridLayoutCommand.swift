// AeroGrid's versioned, narrowly scoped layout snapshot extension.
import AppKit
import Common

struct GridDebugBlindness: Equatable {
    var expires: TimeInterval
    var forget: Bool
}
struct GridDebugBlindRequest: Decodable {
    var windowID: UInt32
    var seconds: Double
    var forget: Bool = false
}
func gridUpdatedBlindness(_ current: [UInt32: GridDebugBlindness], windowID: UInt32,
                         seconds: Double, forget: Bool, now: TimeInterval) throws -> [UInt32: GridDebugBlindness] {
    guard seconds.isFinite, seconds == 0 || (1...600).contains(seconds) else {
        throw NSError(domain: "GridDebugBlind", code: 1)
    }
    var result = current
    result[windowID] = seconds == 0 ? nil : GridDebugBlindness(expires: now + seconds, forget: forget)
    return result
}
func gridFilterBlindWindows<Key: Hashable>(_ lists: [Key: [UInt32]],
    blindness: [UInt32: GridDebugBlindness], now: TimeInterval)
    -> (lists: [Key: [UInt32]], blindness: [UInt32: GridDebugBlindness]) {
    let active = blindness.filter { $0.value.expires > now }
    return (lists.mapValues { $0.filter { active[$0] == nil } }, active)
}
@MainActor var gridDebugBlindness: [UInt32: GridDebugBlindness] = [:]
@MainActor private func gridScheduleDebugBlindRefresh(_ event: RefreshSessionEvent, after delay: TimeInterval) {
    Task { @MainActor in
        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        scheduleCancellableCompleteRefreshSession(event)
    }
}
@MainActor private func gridDebugForgets(_ id: UInt32) -> Bool {
    guard let state = gridDebugBlindness[id] else { return false }
    return gridOwnsBackendUI() && state.forget && state.expires > ProcessInfo.processInfo.systemUptime
}

struct GridLayoutNode: Codable {
    var id: UInt32?
    var pid: Int32?
    var weight: Double
    var orientation: String?
    var layout: String?
    var fullscreen: Bool?
    var children: [GridLayoutNode]?
}
struct GridFloat: Codable {
    var id: UInt32
    var pid: Int32
    var x: Double; var y: Double; var width: Double; var height: Double
    var pinned: Bool?
}
struct GridLayoutSnapshot: Codable {
    var version = 1
    var boot: String
    var tree: GridLayoutNode
    var floating: [GridFloat]
    var focus: UInt32?
}
struct GridWindowHome: Codable {
    var id: UInt32
    var pid: Int32
    var boot: String
    var workspace: String
    var floating: Bool
}

func gridShouldRetainFullscreenHome(fullscreen: Bool, explicitClose: Bool, terminated: Bool, owned: Bool) -> Bool {
    owned && fullscreen && !explicitClose && !terminated
}

struct GridPendingHomePruning {
    var absentSince: TimeInterval?

    mutating func shouldDiscard(processAlive: Bool, sameBoot: Bool, ownerMatches: Bool, locked: Bool, now: TimeInterval) -> Bool {
        guard processAlive && sameBoot else { return true }
        // A locked sample breaks the continuous unlocked observation interval.
        guard !locked && !ownerMatches else { absentSince = nil; return false }
        if absentSince == nil { absentSince = now }
        return now - (absentSince ?? now) >= 10
    }
}

@MainActor func gridSessionIsLocked() -> Bool {
    let session = CGSessionCopyCurrentDictionary() as? [String: Any]
    return session?["CGSSessionScreenIsLocked"] as? Bool ?? false
}

@MainActor func gridRetainFullscreenHome(_ window: MacWindow) {
    gridForgetNativeFocus(window.windowId)
    guard !gridDebugForgets(window.windowId), let workspace = window.nodeWorkspace else { return }
    var floating = window.isFloating
    if case .macos(let previous) = window.layoutReason { floating = previous == .floatingWindowsContainer }
    gridPendingWindowHomes[window.windowId] = GridWindowHome(id: window.windowId, pid: window.app.pid,
        boot: gridBootIdentity(), workspace: workspace.name, floating: floating)
    gridPendingHomePruning.removeValue(forKey: window.windowId)
    gridMinimumWidthTracker.forget(windowID: window.windowId)
    // A collected window is no longer observed, so its unknown-evidence interval does not continue.
    gridFullscreenUnknownTracker.clear(windowID: window.windowId)
}

struct GridNativeRecoveryEvidence {
    var boot: String
    var owners: [UInt32: Int32]
    var monitors: [UInt32: Int]

    func validates(_ home: GridWindowHome) -> Bool {
        home.boot == boot && owners[home.id] == home.pid && monitors[home.id] != nil
    }
}

struct GridDeferredNativeWindow {
    var home: GridWindowHome
    var monitor: Int
    var appName: String
    var bundleID: String
    var spaceIDs: [UInt64]? = nil

    var inventory: [String: Any] {
        ["id": home.id, "pid": home.pid, "boot": home.boot, "workspace": home.workspace,
         "floating": home.floating, "monitor": monitor, "nativeMonitor": monitor,
         "nativeFullscreen": true, "nativeSpace": GridNativeSpaceKind.fullscreen.rawValue,
         "appName": appName, "bundleID": bundleID, "title": appName]
    }
    func matches(workspace: String, monitor: Int) -> Bool {
        home.workspace == workspace && self.monitor == monitor
    }
    @MainActor func owns(_ window: Window, in workspace: Workspace) -> Bool {
        window.windowId == home.id && window.app.pid == home.pid && home.workspace == workspace.name &&
            window.parent === workspace.macOsNativeFullscreenWindowsContainer
    }
}
@MainActor private var gridPendingHomePruning: [UInt32: GridPendingHomePruning] = [:]
@MainActor private var gridPendingWindowHomes: [UInt32: GridWindowHome] = [:]

@MainActor private func gridDeferredNativeWindows(displays: [GridNativeDisplay]? = nativeDisplays(),
                                                   observedOwners: [UInt32: Int32]? = nil) -> [GridDeferredNativeWindow] {
    let pending = gridPendingWindowHomes.values.filter { !gridDebugForgets($0.id) && Window.get(byId: $0.id) == nil }
    guard !pending.isEmpty, let displays else { return [] }
    var owners = observedOwners ?? [:]
    if observedOwners == nil {
        let entries = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
        for entry in entries {
            if let window = GridServerWindow(entry, includeGeometry: false) { owners[window.id] = window.pid }
        }
    }
    var evidence = GridNativeRecoveryEvidence(boot: gridBootIdentity(), owners: owners, monitors: [:])
    var memberships: [UInt32: [UInt64]] = [:]
    for home in pending where home.boot == evidence.boot && owners[home.id] == home.pid {
        let spaceIDs = gridWindowSpaceIDs(home.id)
        memberships[home.id] = spaceIDs
        evidence.monitors[home.id] = gridNativeMonitor(windowSpaces: spaceIDs, displays: displays)?.monitorId_oneBased
    }
    return pending.sorted { $0.id < $1.id }.compactMap { home in
        guard evidence.validates(home), let monitor = evidence.monitors[home.id],
              let app = NSRunningApplication(processIdentifier: home.pid), !app.isTerminated else { return nil }
        return GridDeferredNativeWindow(home: home, monitor: monitor,
            appName: app.localizedName ?? "Application", bundleID: app.bundleIdentifier ?? "", spaceIDs: memberships[home.id])
    }
}

struct GridMinimumWidthTracker {
    private struct Candidate {
        var frame: [CGFloat]
        var width: CGFloat
        var since: TimeInterval
    }
    private var candidates: [String: Candidate] = [:]

    mutating func observe(identity: String, requested: Rect?, actual: Rect?, display: Rect, now: TimeInterval) -> Double {
        guard let requested, let actual, actual.width > requested.width + 1 else {
            candidates.removeValue(forKey: identity)
            return 0
        }
        let frame = [requested.minX, requested.minY, requested.width, requested.height,
                     display.minX, display.minY, display.width, display.height]
        if let previous = candidates[identity], previous.frame == frame,
           abs(previous.width - actual.width) <= 1 {
            return now - previous.since >= 1 ? Double(actual.width) : 0
        }
        if candidates.count >= 4096 { candidates.removeAll() }
        candidates[identity] = Candidate(frame: frame, width: actual.width, since: now)
        return 0
    }

    mutating func forget(windowID: UInt32) {
        candidates = candidates.filter { !$0.key.hasSuffix(":\(windowID)") }
    }
}
@MainActor private var gridMinimumWidthTracker = GridMinimumWidthTracker()

@MainActor func gridForgetRecoveredWindowHome(_ id: UInt32) {
    gridPendingWindowHomes.removeValue(forKey: id)
    gridPendingHomePruning.removeValue(forKey: id)
    gridMinimumWidthTracker.forget(windowID: id)
    gridFullscreenUnknownTracker.clear(windowID: id)
}

/// During AX rediscovery the global closed-window cache would briefly
/// restore a fullscreen as a float and replay every monitor's old layout.
/// Install its exact retained home before that cache, or a cancellable
/// refresh, gets a chance to discard the original parent kind.
@MainActor func gridReattachNativeWindow(
    _ window: Window,
    ownsBackendUI: Bool = gridOwnsBackendUI(),
    nativeSpaceKind: @MainActor (UInt32) -> GridNativeSpaceKind = { gridNativeSpaceKind(windowID: $0) },
) -> Bool {
    guard ownsBackendUI, let home = gridPendingWindowHomes[window.windowId],
          home.pid == window.app.pid, home.boot == gridBootIdentity(),
          window.parent is TilingContainer || window.parent is FloatingWindowsContainer,
          nativeSpaceKind(window.windowId) == .fullscreen else { return false }
    gridApplyRecoveredWindowHome(window, ownsBackendUI: true, nativeSpaceKind: { _ in .fullscreen })
    return window.parent is MacosFullscreenWindowsContainer
}

@MainActor func gridApplyRecoveredWindowHome(
    _ window: Window,
    ownsBackendUI: Bool = gridOwnsBackendUI(),
    nativeSpaceKind: @MainActor (UInt32) -> GridNativeSpaceKind = { gridNativeSpaceKind(windowID: $0) },
) {
    guard let home = gridPendingWindowHomes[window.windowId] else { return }
    guard home.boot == gridBootIdentity(), window.app.pid == home.pid else {
        gridForgetRecoveredWindowHome(window.windowId)
        return
    }
    let workspace = Workspace.get(byName: home.workspace)
    if window.parent is MacosFullscreenWindowsContainer {
        window.bind(to: workspace.macOsNativeFullscreenWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        window.layoutReason = .macos(prevParentKind: home.floating ? .floatingWindowsContainer : .tilingContainer)
    } else if window.parent is MacosHiddenAppsWindowsContainer {
        window.bind(to: workspace.macOsNativeHiddenAppsWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        window.layoutReason = .macos(prevParentKind: home.floating ? .floatingWindowsContainer : .tilingContainer)
    } else if window.layoutReason != .standard {
        return
    } else if ownsBackendUI && nativeSpaceKind(window.windowId) == .fullscreen {
        window.bind(to: workspace.macOsNativeFullscreenWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        window.layoutReason = .macos(prevParentKind: home.floating ? .floatingWindowsContainer : .tilingContainer)
    } else if home.floating {
        window.bindAsFloatingWindow(to: workspace)
    } else {
        window.bind(to: workspace.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
    }
    gridForgetRecoveredWindowHome(window.windowId)
}
@MainActor private var gridNativeLayoutSnapshots: [String: GridLayoutSnapshot] = [:]
@MainActor private let gridBackendSession = UUID().uuidString

@MainActor func gridRememberNativeLayout(_ workspace: Workspace) async {
    if !workspace.macOsNativeFullscreenWindowsContainer.children.isEmpty,
       gridNativeLayoutSnapshots[workspace.name] != nil { return }
    // Closing a native window may skip the normal fullscreen-exit callback.
    gridNativeLayoutSnapshots.removeValue(forKey: workspace.name)
    let command = GridLayoutCommand(args: GridLayoutCmdArgs(rawArgs: []))
    if let json = try? await command.snapshot(workspace), let saved = try? JSONDecoder().decode(GridLayoutSnapshot.self, from: Data(json.utf8)) {
        gridNativeLayoutSnapshots[workspace.name] = saved
    }
}
@MainActor func gridRestoreAfterNativeExit(_ workspace: Workspace) {
    guard workspace.macOsNativeFullscreenWindowsContainer.children.isEmpty,
          var saved = gridNativeLayoutSnapshots.removeValue(forKey: workspace.name) else { return }
    let command = GridLayoutCommand(args: GridLayoutCmdArgs(rawArgs: []))
    saved.tree = command.reconcileNativeTree(saved.tree, workspace)
    command.restore(saved, workspace)
}
private let gridBootSession: String = {
    // Unlike kern.boottime, this identifier survives wall-clock adjustments and backend relaunches.
    var bytes = [CChar](repeating: 0, count: 37)
    var size = bytes.count
    let status = unsafe sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0)
    if status == 0, size == bytes.count, bytes.last == 0 {
        let value = String(decoding: bytes.dropLast().map { UInt8(bitPattern: $0) }, as: UTF8.self)
        if let uuid = UUID(uuidString: value) { return uuid.uuidString }
    }
    // On failure, trust this process's observations only.
    return UUID().uuidString
}()

private func gridBootIdentity() -> String { gridBootSession }

private func gridLegacyBootTime() -> String? {
    var boot = timeval()
    var size = MemoryLayout<timeval>.size
    guard unsafe sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0, boot.tv_sec > 0 else { return nil }
    return String(boot.tv_sec)
}
struct GridLayoutCommand: Command {
    let args: GridLayoutCmdArgs
    var shouldResetClosedWindowsCache: Bool { !["status", "snapshot", "debug-blind", "plan-fullscreen-exits"].contains(args.operation.val) }
    func run(_ env: CmdEnv, _ io: CmdIo) async -> BinaryExitCode {
        await run(env, io, ownsBackendUI: gridOwnsBackendUI())
    }
    @MainActor func run(_ env: CmdEnv, _ io: CmdIo, ownsBackendUI: Bool,
                        nativeSpaceKind: @MainActor (UInt32) -> GridNativeSpaceKind = { gridNativeSpaceKind(windowID: $0) }) async -> BinaryExitCode {
        do {
            if args.operation.val == "debug-blind" {
                guard gridOwnsBackendUI() else { return .fail(io.err("Unknown grid-layout operation")) }
                guard let data = args.data else { return .fail(io.err("Expected debug blindness JSON")) }
                let request = try JSONDecoder().decode(GridDebugBlindRequest.self, from: Data(data.utf8))
                let now = ProcessInfo.processInfo.systemUptime
                gridDebugBlindness = try gridUpdatedBlindness(gridDebugBlindness, windowID: request.windowID,
                    seconds: request.seconds, forget: request.forget, now: now)
                if gridDebugForgets(request.windowID) { gridForgetRecoveredWindowHome(request.windowID) }
                // Socket commands run light sessions, which never collect or discover windows. Schedule complete
                // refreshes so the blindness takes effect now and lifts at expiry even when no other event arrives.
                gridScheduleDebugBlindRefresh(.socketServer(args), after: 0.1)
                if request.seconds > 0 { gridScheduleDebugBlindRefresh(.socketServer(args), after: request.seconds + 0.2) }
                let response = try JSONSerialization.data(withJSONObject: ["windowID": Double(request.windowID),
                    "seconds": max(0, (gridDebugBlindness[request.windowID]?.expires ?? now) - now)])
                return .succ(io.out(String(decoding: response, as: UTF8.self)))
            }
            if args.operation.val == "management-status" { return .succ(io.out(try gridManagementStatus())) }
            if args.operation.val == "status" {
                guard isUnitTest || AXIsProcessTrusted() else { return .fail(io.err("AeroGrid Backend needs Accessibility permission")) }
                guard isUnitTest || gridBackendReady else { return .fail(io.err("AeroGrid Backend is still starting")) }
                return .succ(io.out(try await status(ownsBackendUI: ownsBackendUI, includeDiagnostics: args.data == "diagnostics")))
            }
            if args.operation.val == "native-status" { return .succ(io.out(try gridNativeStatus())) }
            if args.operation.val == "native-focus" {
                guard let id = args.data.flatMap(UInt64.init) else { return .fail(io.err("Expected native Space ID")) }
                try await gridNativeFocusSpace(id)
                return .succ
            }
            if args.operation.val == "plan-fullscreen-exits" {
                guard ownsBackendUI, let data = args.data,
                      let plans = GridFullscreenExit.validated(
                        try JSONDecoder().decode([GridFullscreenExit].self, from: Data(data.utf8)), boot: gridBootIdentity()
                      ) else { return .fail(io.err("Invalid fullscreen exit plan")) }
                gridFullscreenExits = plans
                return .succ
            }
            if args.operation.val == "recover-homes" {
                guard let data = args.data else { return .fail(io.err("Expected window homes JSON")) }
                let homes = try JSONDecoder().decode([GridWindowHome].self, from: Data(data.utf8))
                guard homes.count <= 4096, Set(homes.map(\.id)).count == homes.count,
                      homes.allSatisfy({ !$0.workspace.isEmpty && $0.workspace.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil }) else {
                    return .fail(io.err("Invalid window homes"))
                }
                let boot = gridBootIdentity()
                for home in homes where home.boot == boot {
                    gridPendingWindowHomes[home.id] = home
                    if let window = Window.get(byId: home.id) { gridApplyRecoveredWindowHome(window) }
                }
                return .succ
            }
            if args.operation.val == "move-fullscreen-window" && !ownsBackendUI {
                return .fail(io.err("Unknown grid-layout operation"))
            }
            guard let target = args.resolveTargetOrReportError(env, io) else { return .fail }
            let ws = target.workspace
            switch args.operation.val {
            case "move-window":
                guard let data = args.data?.data(using: .utf8) else { return .fail(io.err("Expected window identity")) }
                let identity = try JSONDecoder().decode(GridMoveIdentity.self, from: data)
                guard identity.boot == gridBootIdentity(), let window = Window.get(byId: identity.id), window.app.pid == identity.pid else { return .fail(io.err("Window identity changed")) }
                guard !(window.parent is MacosFullscreenWindowsContainer) else { return .fail(io.err("Exit fullscreen before moving this window into a different group")) }
                return moveWindowToWorkspace(window, ws, io, focusFollowsWindow: false, failIfNoop: false)
            case "move-fullscreen-window":
                guard let data = args.data?.data(using: .utf8) else { return .fail(io.err("Expected window identity")) }
                let identity = try JSONDecoder().decode(GridMoveIdentity.self, from: data)
                guard identity.boot == gridBootIdentity(), let window = Window.get(byId: identity.id), window.app.pid == identity.pid else { return .fail(io.err("Window identity changed")) }
                let reason: LayoutReason
                if window.parent is MacosFullscreenWindowsContainer {
                    reason = window.layoutReason
                } else {
                    guard !(window.parent is MacosHiddenAppsWindowsContainer), window.layoutReason == .standard,
                          nativeSpaceKind(window.windowId) == .fullscreen else { return .fail(io.err("Window is not in native fullscreen")) }
                    reason = .macos(prevParentKind: window.isFloating ? .floatingWindowsContainer : .tilingContainer)
                }
                let destination = ws.macOsNativeFullscreenWindowsContainer
                if window.parent !== destination {
                    let wasFocused = focus.windowOrNil === window
                    window.bind(to: destination, adaptiveWeight: 1, index: INDEX_BIND_LAST)
                    window.layoutReason = reason
                    // FrozenFocus still names the source workspace after binding. Carry only the logical
                    // focus with the window; its native fullscreen Space is already active.
                    if wasFocused { _ = window.focusWindow() }
                }
                return .succ
            case "constraints":
                var widths: [String: Double] = [:]
                let boot = gridBootIdentity()
                for window in ws.rootTilingContainer.allLeafWindowsRecursive where !window.isFullscreen && window.app.rawAppBundleId != "local.AeroGrid" {
                    let identity = "\(boot):\(window.app.pid):\(window.windowId)"
                    widths[identity] = 0
                    // Hidden/native-transition frames aren't evidence of an app's minimum size.
                    // Confirm a stable rejection over separate observations after AX has settled.
                    let eligible = ws.isVisible && ws.macOsNativeFullscreenWindowsContainer.children.isEmpty && window.layoutReason == .standard
                    let actual = eligible ? (try? await window.getAxRect(.nonCancellable)) : nil
                    widths[identity] = gridMinimumWidthTracker.observe(identity: identity,
                        requested: eligible ? window.lastAppliedLayoutPhysicalRect : nil,
                        actual: actual, display: ws.workspaceMonitor.visibleRect, now: ProcessInfo.processInfo.systemUptime)
                }
                return .succ(io.out(String(decoding: try JSONEncoder().encode(widths), as: UTF8.self)))
            case "check-target", "activate-target":
                guard let data = args.data?.data(using: .utf8) else { return .fail(io.err("Expected target JSON")) }
                let request = try JSONDecoder().decode(GridActivationTarget.self, from: data)
                guard let monitor = sortedMonitorInfos.first(where: { $0.monitorId_oneBased == request.monitor }) else { return .fail(io.err("Target display unavailable")) }
                if let forced = ws.forceAssignedMonitor, forced.monitorId_oneBased != request.monitor { return .fail(io.err("Workspace is force-assigned to another display")) }
                if let id = request.window, Window.get(byId: id) == nil,
                   let deferred = gridDeferredNativeWindows().first(where: { $0.home.id == id }),
                   deferred.matches(workspace: ws.name, monitor: request.monitor) {
                    if args.operation.val == "activate-target" {
                        gridPendingWorkspaces.insert(ws.name)
                        defer { gridPendingWorkspaces.remove(ws.name) }
                        try await gridActivateUndiscoveredNativeWindow(id, monitor: monitor)
                        guard let app = NSRunningApplication(processIdentifier: deferred.home.pid), !app.isTerminated else {
                            return .fail(io.err("Fullscreen window owner exited"))
                        }
                        let macApp = try await MacApp.getOrRegister(app)
                        let selected = try await macApp?.gridDiscoverWindow(id)
                        guard gridNativeWindowIsVisible(id),
                              gridNativeMonitor(windowID: id)?.monitorId_oneBased == request.monitor else {
                            return .fail(io.err("Fullscreen destination did not become visible"))
                        }
                        if let selected, deferred.owns(selected, in: ws) {
                            _ = selected.focusWindow()
                            selected.nativeFocus()
                        }
                    }
                    return .succ
                }
                let window: Window?
                if let id = request.window {
                    guard let selected = fullscreenTarget(id, in: ws, owned: ownsBackendUI, nativeSpaceKind: nativeSpaceKind) else {
                        return .fail(io.err("Fullscreen window no longer exists in this space"))
                    }
                    if !isUnitTest, gridNativeMonitor(windowID: id)?.monitorId_oneBased != request.monitor { return .fail(io.err("Fullscreen belongs to another physical display")) }
                    window = selected
                } else {
                    window = gridNormalWindow(ws)
                }
                if args.operation.val == "activate-target" {
                    gridPendingWorkspaces.insert(ws.name)
                    defer { gridPendingWorkspaces.remove(ws.name) }
                    if request.window == nil {
                        guard placeWorkspaceOnMonitor(ws, targetMonitor: monitor) else { return .fail(io.err("Workspace assignment conflict")) }
                    } else if let window, let parent = window.parent, !(parent is MacosFullscreenWindowsContainer) {
                        if window.layoutReason == .standard {
                            await gridRememberNativeLayout(ws)
                            guard window.parent === parent,
                                  fullscreenTarget(window.windowId, in: ws, owned: ownsBackendUI, nativeSpaceKind: nativeSpaceKind) === window else {
                                return .fail(io.err("Fullscreen window no longer exists in this space"))
                            }
                            if window.layoutReason == .standard { window.layoutReason = .macos(prevParentKind: parent.kind) }
                        }
                        window.bind(to: ws.macOsNativeFullscreenWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
                    }
                    try await gridNativeActivate(ws, selected: window, normal: request.window == nil, targetMonitor: monitor,
                                                 preferDirectFocus: ownsBackendUI)
                    if let window {
                        guard window.focusWindow() else { return .fail(io.err("Window could not be focused")) }
                        window.nativeFocus()
                    } else {
                        guard ws.focusWorkspace() else { return .fail(io.err("Workspace could not be focused")) }
                    }
                }
            case "check":
                guard let id = args.data.flatMap(Int.init), let monitor = sortedMonitorInfos.first(where: { $0.monitorId_oneBased == id }) else { return .fail(io.err("Target display unavailable")) }
                if let forced = ws.forceAssignedMonitor, forced.monitorId_oneBased != id { return .fail(io.err("Workspace '\(ws.name)' is force-assigned to another display")) }
                try gridNativeCheck(ws, monitor: monitor)
            case "snapshot":
                return .succ(io.out(try await snapshot(ws)))
            case "restore":
                guard let data = args.data?.data(using: .utf8) else { return .fail(io.err("Missing --data JSON")) }
                let saved = try JSONDecoder().decode(GridLayoutSnapshot.self, from: data)
                var ids = Set<UInt32>()
                try validate(saved.tree, depth: 0, ids: &ids)
                guard saved.version == 1 else { return .fail(io.err("Unsupported layout snapshot version")) }
                guard saved.boot == gridBootIdentity() else { return .fail(io.err("Layout IDs expired after reboot; apply a fresh profile")) }
                if !ws.macOsNativeFullscreenWindowsContainer.children.isEmpty { gridNativeLayoutSnapshots[ws.name] = saved }
                restore(saved, ws)
            case "compact", "wide", "vertical":
                let root = ws.rootTilingContainer
                if args.operation.val == "compact" {
                    // Flatten only the compact profile; the wide tree is serialized independently.
                    let windows = root.allLeafWindowsRecursive
                    for w in windows { w.bind(to: root, adaptiveWeight: 1, index: INDEX_BIND_LAST) }
                    for child in root.children where child is TilingContainer { child.unbindFromParent() }
                    root.layout = .accordion; root.changeOrientation(.h)
                    if var saved = gridNativeLayoutSnapshots[ws.name] {
                        func leaves(_ n: GridLayoutNode) -> [GridLayoutNode] { n.id != nil ? [n] : (n.children ?? []).flatMap(leaves) }
                        saved.tree = GridLayoutNode(weight: 1, orientation: "h", layout: "accordion", children: leaves(saved.tree))
                        gridNativeLayoutSnapshots[ws.name] = saved
                    }
                } else {
                    root.layout = .tiles; root.changeOrientation(args.operation.val == "vertical" ? .v : .h)
                }
                clampFloating(ws)
            case "activate":
                gridPendingWorkspaces.insert(ws.name)
                defer { gridPendingWorkspaces.remove(ws.name) }
                let window = gridActivationWindow(ws)
                try await gridNativeActivate(ws)
                let focused = window?.visualWorkspace === ws ? window?.focusWindow() ?? false : ws.focusWorkspace()
                guard focused else { return .fail(io.err("Workspace assignment conflict")) }
                // Explicit native focus also raises native fullscreen without toggling it off.
                if window?.visualWorkspace === ws { window?.nativeFocus() }
            default: return .fail(io.err("Unknown grid-layout operation"))
            }
            return .succ
        } catch { return .fail(io.err("grid-layout: \(error.localizedDescription)")) }
    }

    @MainActor private func fullscreenTarget(_ id: UInt32, in workspace: Workspace, owned: Bool,
                                             nativeSpaceKind: @MainActor (UInt32) -> GridNativeSpaceKind) -> Window? {
        guard let window = Window.get(byId: id), window.nodeWorkspace === workspace else { return nil }
        if window.parent is MacosFullscreenWindowsContainer { return window }
        // AX rediscovery and cached layout recovery can both leave fullscreen windows in normal containers.
        guard owned, window.parent is TilingContainer || window.parent is FloatingWindowsContainer,
              nativeSpaceKind(id) == .fullscreen else { return nil }
        return window
    }

    @MainActor private func status(ownsBackendUI: Bool, includeDiagnostics: Bool) async throws -> String {
        let nativeDisplaySnapshot = nativeDisplays()
        let displays: [[String: Any]] = sortedMonitorInfos.map { m in
            let index = m.monitorAppKitNsScreenScreensId - 1
            let screen = NSScreen.screens[index]
            let cg = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            let uuid = CGDisplayCreateUUIDFromDisplayID(cg)?.takeRetainedValue()
            let id = uuid.map { CFUUIDCreateString(nil, $0) as String } ?? "unknown-\(cg)"
            return ["id": id, "monitor": m.monitorId_oneBased ?? 0, "name": m.name,
                    "builtin": CGDisplayIsBuiltin(cg) != 0, "width": m.visibleRect.width, "height": m.visibleRect.height]
        }
        let visible = Dictionary(uniqueKeysWithValues: sortedMonitorInfos.map { (String($0.monitorId_oneBased ?? 0), $0.activeWorkspace.name) })
        var nativeHomes = gridNativeWorkspaceMonitors(displays: nativeDisplaySnapshot)
        var nativeVisible = gridNativeVisibleWindows(displays: nativeDisplaySnapshot)
        let focusedWindow = focus.windowOrNil
        let frontmostPID = includeDiagnostics ? NSWorkspace.shared.frontmostApplication?.processIdentifier : nil
        let heldWorkspace = includeDiagnostics ? gridFocusRecovery.diagnosticHeldWorkspace : nil
        let focusedMonitor = focusedWindow.flatMap { gridNativeMonitor($0, displays: nativeDisplaySnapshot)?.monitorId_oneBased }
            ?? focus.workspace.workspaceMonitor.monitorId_oneBased ?? 1
        let boot = gridBootIdentity()
        let actualHomes: [GridWindowHome] = Workspace.all.flatMap { workspace in
            workspace.allLeafWindowsRecursive.map { window in
                var floating = window.isFloating
                if case .macos(let previous) = window.layoutReason { floating = previous == .floatingWindowsContainer }
                return GridWindowHome(id: window.windowId, pid: window.app.pid, boot: boot, workspace: workspace.name, floating: floating)
            }
        }
        var homeByID = Dictionary(uniqueKeysWithValues: actualHomes.map { ($0.id, $0) })
        let locked = gridSessionIsLocked()
        let now = ProcessInfo.processInfo.systemUptime
        let entries = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
        var serverWindows: [UInt32: GridServerWindow] = [:]
        for entry in entries {
            if let window = GridServerWindow(entry, includeGeometry: includeDiagnostics) { serverWindows[window.id] = window }
        }
        for home in Array(gridPendingWindowHomes.values) {
            if gridDebugForgets(home.id) { gridForgetRecoveredWindowHome(home.id); continue }
            var policy = gridPendingHomePruning[home.id] ?? GridPendingHomePruning()
            let app = NSRunningApplication(processIdentifier: home.pid)
            if policy.shouldDiscard(processAlive: isUnitTest || (app != nil && app?.isTerminated == false),
                sameBoot: home.boot == boot, ownerMatches: serverWindows[home.id]?.pid == home.pid, locked: locked, now: now) {
                gridForgetRecoveredWindowHome(home.id)
                continue
            }
            gridPendingHomePruning[home.id] = policy
            homeByID[home.id] = home
        }
        let homes = try JSONSerialization.jsonObject(with: JSONEncoder().encode(homeByID.keys.sorted().compactMap { homeByID[$0] }))
        var inventory: [[String: Any]] = []
        var placements: [String: [String: Any]] = [:]
        for ws in Workspace.all {
            for window in ws.allLeafWindowsRecursive where window.app.rawAppBundleId != "local.AeroGrid" {
                let native = window.parent is MacosFullscreenWindowsContainer
                let spaceIDs = gridWindowSpaceIDs(window.windowId)
                var value: [String: Any] = ["id": window.windowId, "pid": window.app.pid, "boot": boot,
                    "workspace": ws.name, "floating": window.isFloating, "monitor": ws.workspaceMonitor.monitorId_oneBased ?? 0,
                    "title": (try? await window.getTitle(.nonCancellable)) ?? "",
                    "appName": window.app.name ?? "Application", "bundleID": window.app.rawAppBundleId ?? "",
                    "nativeFullscreen": native,
                    "nativeSpace": gridClassifyNativeSpace(windowSpaces: spaceIDs, displays: nativeDisplaySnapshot).rawValue]
                if window.isFloating && window.gridPinned {
                    value["pinned"] = true
                }
                if ownsBackendUI && gridWindowHasWorkspaceRule(window) { value["ruled"] = true }
                if native, let monitor = gridNativeMonitor(windowSpaces: spaceIDs, displays: nativeDisplaySnapshot)?.monitorId_oneBased { value["nativeMonitor"] = monitor }
                inventory.append(value)
                if includeDiagnostics {
                    placements[String(window.windowId)] = gridWindowPlacement(
                        serverWindow: serverWindows[window.windowId], pid: window.app.pid, spaceIDs: spaceIDs, deferred: false)
                }
            }
        }
        let deferredWindows = gridPendingWindowHomes.isEmpty ? [] : gridDeferredNativeWindows(
            displays: nativeDisplaySnapshot, observedOwners: serverWindows.mapValues(\.pid))
        for deferred in deferredWindows {
            inventory.append(deferred.inventory)
            nativeHomes[deferred.home.workspace] = deferred.monitor
            if nativeDisplaySnapshot?.contains(where: { deferred.spaceIDs?.contains($0.current) == true }) == true {
                nativeVisible[String(deferred.monitor)] = deferred.home.id
            }
            if includeDiagnostics {
                placements[String(deferred.home.id)] = gridWindowPlacement(
                    serverWindow: serverWindows[deferred.home.id], pid: deferred.home.pid,
                    spaceIDs: deferred.spaceIDs, deferred: true)
            }
        }
        var value: [String: Any] = ["windows": inventory, "nativeVisible": nativeVisible, "displays": displays, "visible": visible, "nativeHomes": nativeHomes, "backendSession": gridBackendSession, "windowHomes": homes,
                                  "focusedMonitor": focusedMonitor,
                                  "focusedWindow": focusedWindow.map { NSNumber(value: $0.windowId) } ?? NSNull(), "extensionVersion": 3]
        value["bootSession"] = boot
        value["legacyBootTime"] = gridLegacyBootTime()
        if includeDiagnostics {
            let workspaces = Workspace.all.map { workspace in
                ["name": workspace.name, "monitor": workspace.workspaceMonitor.monitorId_oneBased ?? 0] as [String: Any]
            }
            let displayFrames = Dictionary(uniqueKeysWithValues: sortedMonitorInfos.compactMap { monitor -> (String, [String: Double])? in
                let screen = NSScreen.screens[monitor.monitorAppKitNsScreenScreensId - 1]
                guard let id = monitor.monitorId_oneBased,
                      let cg = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
                      let frame = gridDiagnosticFrame(CGDisplayBounds(cg)) else { return nil }
                return (String(id), frame)
            })
            var diagnostic: [String: Any] = ["windows": placements, "workspaces": workspaces,
                "displayFrames": displayFrames, "locked": locked, "pendingWindowIDs": gridPendingWindowHomes.keys.sorted()]
            diagnostic["focusHoldWorkspace"] = heldWorkspace
            if let frontmostPID, let focusedWindow {
                diagnostic["frontmostMatchesFocusedWindowOwner"] = frontmostPID == focusedWindow.app.pid
            }
            if let nativeDisplaySnapshot {
                let monitorsByID = Dictionary(displays.compactMap { display -> (String, Int)? in
                    guard let id = display["id"] as? String, let monitor = display["monitor"] as? Int, monitor > 0 else { return nil }
                    return (id.lowercased(), monitor)
                }, uniquingKeysWith: { _, last in last })
                diagnostic["nativeDisplays"] = gridDiagnosticNativeCatalog(nativeDisplaySnapshot, monitorsByID: monitorsByID,
                    physicalDisplayCount: displays.count)
            }
            value["placementDiagnostics"] = diagnostic
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
    }
    @MainActor private func captureNode(_ node: TreeNode) -> GridLayoutNode {
        let weight = (node.parent as? TilingContainer).map { Double(node.getWeight($0.orientation)) } ?? 1
        if let w = node as? Window { return GridLayoutNode(id: w.windowId, pid: w.app.pid, weight: weight, fullscreen: w.isFullscreen) }
        let c = node as! TilingContainer
        return GridLayoutNode(weight: weight, orientation: c.orientation == .h ? "h" : "v", layout: c.layout.rawValue, children: c.children.map(captureNode))
    }
    @MainActor fileprivate func reconcileNativeTree(_ remembered: GridLayoutNode, _ ws: Workspace) -> GridLayoutNode {
        let normal = ws.rootTilingContainer.allLeafWindowsRecursive
        let native = ws.macOsNativeFullscreenWindowsContainer.allLeafWindowsRecursive
        let owners = Dictionary(uniqueKeysWithValues: (normal + native).map { ($0.windowId, $0.app.pid) })
        var represented = Set<UInt32>()
        func retain(_ node: GridLayoutNode, missingOnly: Bool) -> GridLayoutNode? {
            if let id = node.id {
                guard owners[id] == node.pid, !missingOnly || !represented.contains(id) else { return nil }
                represented.insert(id)
                return node
            }
            var result = node
            result.children = (node.children ?? []).compactMap { retain($0, missingOnly: missingOnly) }
            return result.children?.isEmpty == false ? result : nil
        }
        let live = captureNode(ws.rootTilingContainer)
        guard var tree = retain(remembered, missingOnly: false) else { return live }
        // Keep fullscreen's original slot and nested ratios, but reconcile closures,
        // moves, and windows opened since entry against the current workspace.
        if let incoming = retain(live, missingOnly: true) {
            if tree.orientation == incoming.orientation, tree.layout == incoming.layout {
                tree.children = (tree.children ?? []) + (incoming.children ?? [])
            } else {
                tree.children = (tree.children ?? []) + [incoming]
            }
        }
        return tree
    }
    @MainActor fileprivate func snapshot(_ ws: Workspace) async throws -> String {
        let rect = ws.workspaceMonitor.visibleRect
        var floats: [GridFloat] = []
        for w in ws.floatingWindows {
            if let r = try await w.getGridSnapshotRect(.nonCancellable) {
                floats.append(GridFloat(id: w.windowId, pid: w.app.pid, x: (r.minX - rect.minX) / max(rect.width, 1), y: (r.minY - rect.minY) / max(rect.height, 1), width: r.width / max(rect.width, 1), height: r.height / max(rect.height, 1), pinned: w.gridPinned ? true : nil))
            }
        }
        if ws.macOsNativeFullscreenWindowsContainer.children.isEmpty {
            gridNativeLayoutSnapshots.removeValue(forKey: ws.name)
        }
        let tree: GridLayoutNode
        if var remembered = gridNativeLayoutSnapshots[ws.name] {
            tree = reconcileNativeTree(remembered.tree, ws)
            remembered.tree = tree
            gridNativeLayoutSnapshots[ws.name] = remembered
        } else {
            tree = captureNode(ws.rootTilingContainer)
        }
        let saved = GridLayoutSnapshot(boot: gridBootIdentity(), tree: tree, floating: floats, focus: ws.mostRecentWindowRecursive?.windowId)
        return String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
    }
    private func validate(_ node: GridLayoutNode, depth: Int, ids: inout Set<UInt32>) throws {
        guard depth <= 32, node.weight.isFinite, node.weight > 0 else { throw NSError(domain: "Invalid layout weight/depth", code: 1) }
        if let id = node.id {
            guard ids.insert(id).inserted, node.pid != nil, node.children == nil else { throw NSError(domain: "Duplicate/invalid layout leaf", code: 1) }
        } else {
            guard ["h", "v"].contains(node.orientation), ["tiles", "accordion"].contains(node.layout), let children = node.children, children.count <= 512 else { throw NSError(domain: "Invalid layout container", code: 1) }
            for child in children { try validate(child, depth: depth + 1, ids: &ids) }
        }
    }
    @MainActor fileprivate func restore(_ saved: GridLayoutSnapshot, _ ws: Workspace) {
        if !ws.macOsNativeFullscreenWindowsContainer.children.isEmpty {
            gridNativeLayoutSnapshots[ws.name] = saved
        } else {
            gridNativeLayoutSnapshots.removeValue(forKey: ws.name)
        }
        let normal = ws.rootTilingContainer.allLeafWindowsRecursive + ws.floatingWindows
        let allowed = Dictionary(uniqueKeysWithValues: normal.map { ($0.windowId, $0) })
        let old = ws.rootTilingContainer
        // Keep windows bound until replacement exists, then remove the old tree.
        old.unbindFromParent()
        let root = TilingContainer(parent: ws, adaptiveWeight: 1, saved.tree.orientation == "v" ? .v : .h, Layout(rawValue: saved.tree.layout ?? "tiles") ?? .tiles, index: INDEX_BIND_LAST)
        root.gridPreservesStructure = true
        var used = Set<UInt32>()
        func build(_ n: GridLayoutNode, parent: TilingContainer) {
            if let id = n.id {
                guard let w = allowed[id], w.app.pid == n.pid else { return }
                w.bind(to: parent, adaptiveWeight: n.weight, index: INDEX_BIND_LAST)
                w.gridPinned = false
                w.isFullscreen = n.fullscreen ?? false; used.insert(id)
            } else {
                let c = TilingContainer(parent: parent, adaptiveWeight: n.weight, n.orientation == "v" ? .v : .h, Layout(rawValue: n.layout ?? "tiles") ?? .tiles, index: INDEX_BIND_LAST)
                for child in n.children ?? [] { build(child, parent: c) }
                if c.children.isEmpty { c.unbindFromParent() }
            }
        }
        for n in saved.tree.children ?? [] { build(n, parent: root) }
        let r = ws.workspaceMonitor.visibleRect
        for f in saved.floating {
            guard let w = allowed[f.id], w.app.pid == f.pid, !used.contains(f.id) else { continue }
            w.gridPinned = f.pinned == true
            w.isFullscreen = false
            w.bindAsFloatingWindow(to: ws); used.insert(f.id)
            let width = max(100, min(r.width, f.width * r.width)), height = max(100, min(r.height, f.height * r.height))
            let point = CGPoint(x: r.minX + max(0, min(r.width - width, f.x * r.width)), y: r.minY + max(0, min(r.height - height, f.y * r.height)))
            let size = CGSize(width: width, height: height)
            if let mac = w as? MacWindow { mac.gridSetFloatingFrame(point, size: size, in: ws) }
            else { w.setAxFrame(point, size) }
        }
        // New windows retain floating/tiling membership; missing windows simply vanish.
        for w in normal where !used.contains(w.windowId) {
            if !w.isFloating { w.bind(to: root, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST) }
        }
        if let id = saved.focus, let w = allowed[id] { w.markAsMostRecentChild() }
    }
    @MainActor private func clampFloating(_ ws: Workspace) {
        let rect = ws.workspaceMonitor.visibleRect
        for w in ws.floatingWindows {
            let old = w.lastAppliedLayoutPhysicalRect
            let size = CGSize(width: min(rect.width, old?.width ?? 800), height: min(rect.height, old?.height ?? 600))
            w.setAxFrame(CGPoint(x: rect.minX + max(0, (rect.width - size.width) / 2), y: rect.minY + max(0, (rect.height - size.height) / 2)), size)
        }
    }
}

@MainActor func gridManagementStatus() throws -> String {
    let status = ["enabled":TrayMenuModel.shared.isEnabled,"ready":isUnitTest || (gridBackendReady && AXIsProcessTrusted())]
    return String(decoding:try JSONSerialization.data(withJSONObject:status,options:[.sortedKeys]),as:UTF8.self)
}

struct GridActivationTarget: Codable {
    var monitor: Int
    var window: UInt32?
}
struct GridMoveIdentity: Codable, Equatable {
    var id: UInt32
    var pid: Int32
    var boot: String
}
