import AppKit
import Common

/// Raising through Accessibility is best effort. Never activate the app, change
/// the main window, or retry continuously if the owner refuses the request.
@MainActor
func gridUpdateFloatingOrder(_ workspace: Workspace) {
    guard !isUnitTest, gridOwnsBackendUI() else { return }
    let focused = focus.windowOrNil
    for case let window as MacWindow in workspace.floatingWindows where window.gridPinned || window.gridRaiseOnce {
        let once = window.gridRaiseOnce
        window.gridRaiseOnce = false
        guard window !== focused else {
            window.gridRaisedOver = nil
            continue
        }
        guard let focused, focused.nodeWorkspace === workspace, !focused.isFullscreen,
              !(focused.parent is MacosFullscreenWindowsContainer),
              !focused.gridPinned, focused.app.pid != window.app.pid,
              once || window.gridRaisedOver !== focused else { continue }
        window.gridRaisedOver = focused
        Task { @MainActor [weak window, weak focused, weak workspace] in
            try? await Task.sleep(for: .milliseconds(90))
            guard let window, let focused, let workspace, TrayMenuModel.shared.isEnabled,
                  workspace.isVisible, window.nodeWorkspace === workspace, window.isFloating,
                  !window.isHiddenInCorner, !window.macApp.nsApp.isHidden,
                  (window.gridPinned || once), window.gridRaisedOver === focused, focus.windowOrNil === focused,
                  focused.nodeWorkspace === workspace, !focused.isFullscreen, !focused.gridPinned,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == focused.app.pid,
                  !gridSessionIsLocked(), let spaces = gridWindowSpaceIDs(window.windowId),
                  let displays = nativeDisplays(), displays.contains(where: { spaces.contains($0.current) }),
                  gridClassifyNativeSpace(windowSpaces: spaces, displays: displays) == .normal else { return }
            let raised = await window.macApp.gridRaise(window.windowId)
            if window.gridPinned && window.gridRaisedOver === focused { window.gridRaiseFailed = !raised }
        }
    }
}
