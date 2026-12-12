import AppKit

/// One-shot instructions for a visible fullscreen whose card was explicitly
/// separated from its normal siblings. Never persisted by the backend.
struct GridFullscreenExit: Codable {
    let window: GridMoveIdentity
    let source: String
    let destination: String
    let displayID: String

    static func validated(_ plans: [Self], boot: String) -> [UInt32: Self]? {
        guard plans.count <= 32, Set(plans.map(\.window.id)).count == plans.count,
              Set(plans.map(\.destination)).count == plans.count,
              plans.allSatisfy({ $0.window.boot == boot && !$0.displayID.isEmpty &&
                  $0.source != $0.destination && !$0.source.isEmpty &&
                  $0.destination.range(of: "^grid-exit-[0-9a-f]{32}$", options: .regularExpression) != nil
              }) else { return nil }
        return Dictionary(uniqueKeysWithValues: plans.map { ($0.window.id, $0) })
    }

    func matchesNormalSpace(_ displays: [GridNativeDisplay]?, spaces: [UInt64]?) -> Bool {
        guard let display = displays?.first(where: { $0.id == displayID }), spaces == [display.current] else { return false }
        return display.spaces.contains { $0.id == display.current && $0.type == 0 }
    }

    @MainActor func matches(_ live: Window, in home: Workspace) -> Bool {
        live.windowId == window.id && live.app.pid == window.pid && home.name == source &&
            live.parent === home.macOsNativeFullscreenWindowsContainer
    }

    /// Bind directly before the first windowed layout. The original group's
    /// normal windows must never split to make room for this window.
    @MainActor func apply(to live: Window, in home: Workspace, monitor: MonitorInfo) -> Bool {
        guard matches(live, in: home), case .macos(let kind) = live.layoutReason else { return false }
        let target = Workspace.get(byName: destination)
        guard target.isEffectivelyEmpty, !target.isVisible, target.forceAssignedMonitor == nil,
              !config.persistentWorkspaces.contains(destination),
              placeWorkspaceOnMonitor(target, targetMonitor: monitor) else { return false }
        let wasFocused = focus.windowOrNil === live
        live.layoutReason = .standard
        if kind == .floatingWindowsContainer {
            live.bindAsFloatingWindow(to: target)
        } else {
            live.bind(to: target.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
        }
        if wasFocused { _ = live.focusWindow() }
        gridRestoreAfterNativeExit(home)
        resetClosedWindowsCache()
        return true
    }
}

@MainActor var gridFullscreenExits: [UInt32: GridFullscreenExit] = [:]

@MainActor func gridApplyFullscreenExit(_ window: Window, home: Workspace) -> Bool {
    guard let plan = gridFullscreenExits.removeValue(forKey: window.windowId),
          !gridSessionIsLocked(), plan.matchesNormalSpace(nativeDisplays(), spaces: gridWindowSpaceIDs(window.windowId)),
          let monitor = gridMonitor(displayID: plan.displayID) else { return false }
    return plan.apply(to: window, in: home, monitor: monitor)
}
