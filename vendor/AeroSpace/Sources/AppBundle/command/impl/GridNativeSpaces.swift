import AppKit
import Common
import PrivateApi

@MainActor private var gridDesktopSpaces: [String: UInt64] = [:]
private let gridNativeTransitionSettle = Duration.milliseconds(300)

@MainActor func gridActivationWindow(_ workspace: Workspace) -> Window? {
    // Normal windows can become most recent while switching away from native fullscreen.
    // Keep that fullscreen target reachable when returning to its cell.
    workspace.macOsNativeFullscreenWindowsContainer.mostRecentWindowRecursive
        ?? workspace.mostRecentWindowRecursive ?? workspace.anyLeafWindowRecursive
}

struct GridNativeDisplay {
    var id: String
    var current: UInt64
    var spaces: [(id: UInt64, type: Int)]
}

enum GridNativeSpaceKind: String {
    case fullscreen, normal, unknown
}

func gridClassifyNativeSpace(windowSpaces: [UInt64]?, displays: [GridNativeDisplay]?) -> GridNativeSpaceKind {
    guard let displays, let windowSpaces, !windowSpaces.isEmpty else { return .unknown }
    let spaces = displays.flatMap(\.spaces)
    var allFullscreen = true
    for id in windowSpaces {
        let matches = spaces.filter { $0.id == id }
        guard !matches.isEmpty else { return .unknown }
        if matches.contains(where: { $0.type != 4 }) { allFullscreen = false }
    }
    return allFullscreen ? .fullscreen : .normal
}

let gridFullscreenUnknownGrace: TimeInterval = 10

struct GridFullscreenUnknownTracker {
    private var unknownSince: [UInt32: TimeInterval] = [:]

    mutating func shouldExit(windowID: UInt32, now: TimeInterval) -> Bool {
        if let since = unknownSince[windowID] { return now - since >= gridFullscreenUnknownGrace }
        // At capacity a new window waits for room; evicting would restart another window's running interval.
        guard unknownSince.count < 256 else { return false }
        unknownSince[windowID] = now
        return false
    }

    mutating func clear(windowID: UInt32) {
        unknownSince.removeValue(forKey: windowID)
    }
}

@MainActor var gridFullscreenUnknownTracker = GridFullscreenUnknownTracker()

@MainActor func gridNativeSpaceKind(windowID: UInt32, displays: [GridNativeDisplay]?) -> GridNativeSpaceKind {
    gridClassifyNativeSpace(windowSpaces: gridWindowSpaceIDs(windowID), displays: displays)
}

@MainActor func gridWindowSpaceIDs(_ windowID: UInt32) -> [UInt64]? {
    (AeroGridCopyWindowSpaces(windowID) as? [NSNumber])?.map(\.uint64Value)
}

@MainActor func gridNativeSpaceKind(windowID: UInt32) -> GridNativeSpaceKind {
    gridNativeSpaceKind(windowID: windowID, displays: nativeDisplays())
}

@MainActor func nativeDisplays() -> [GridNativeDisplay]? {
    guard let array = AeroGridCopyDisplaySpaces() as? [[String: Any]] else { return nil }
    return array.compactMap { value in
        guard let id = value["Display Identifier"] as? String,
              let current = value["Current Space"] as? [String: Any], let currentID = current["ManagedSpaceID"] as? UInt64,
              let spaces = value["Spaces"] as? [[String: Any]] else { return nil }
        return GridNativeDisplay(id: id, current: currentID, spaces: spaces.compactMap {
            guard let id = $0["ManagedSpaceID"] as? UInt64, let type = $0["type"] as? Int else { return nil }
            return (id, type)
        })
    }
}
@MainActor func gridNativeStatus() throws -> String {
    guard let displays = nativeDisplays() else { throw NSError(domain: "Native Spaces API unavailable", code: 1) }
    let values = displays.map { d -> [String: Any] in
        ["id": d.id, "current": d.current, "spaces": d.spaces.map { ["id": $0.id, "type": UInt64($0.type)] }]
    }
    return String(decoding: try JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]), as: UTF8.self)
}
@MainActor func gridNativeMonitor(_ window: Window) -> MonitorInfo? {
    guard window.parent is MacosFullscreenWindowsContainer else { return nil }
    return gridNativeMonitor(window, displays: nativeDisplays())
}
@MainActor func gridNativeMonitor(_ window: Window, displays: [GridNativeDisplay]?) -> MonitorInfo? {
    guard window.parent is MacosFullscreenWindowsContainer else { return nil }
    return gridNativeMonitor(windowID: window.windowId, displays: displays)
}
@MainActor func gridNativeMonitor(windowID: UInt32) -> MonitorInfo? {
    gridNativeMonitor(windowID: windowID, displays: nativeDisplays())
}
@MainActor func gridNativeMonitor(windowID: UInt32, displays: [GridNativeDisplay]?) -> MonitorInfo? {
    guard let displays else { return nil }
    return gridNativeMonitor(windowSpaces: gridWindowSpaceIDs(windowID), displays: displays)
}

@MainActor func gridNativeMonitor(windowSpaces: [UInt64]?, displays: [GridNativeDisplay]?) -> MonitorInfo? {
    guard let displays, let windowSpaces,
          let display = displays.first(where: { d in d.spaces.contains { $0.type == 4 && windowSpaces.contains($0.id) } }) else { return nil }
    return gridMonitor(displayID: display.id)
}

@MainActor func gridMonitor(displayID: String) -> MonitorInfo? {
    sortedMonitorInfos.first { monitor in
        let screen = NSScreen.screens[monitor.monitorAppKitNsScreenScreensId - 1]
        let cg = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(cg)?.takeRetainedValue() else { return false }
        return CFUUIDCreateString(nil, uuid) as String == displayID
    }
}

@MainActor func gridNativeWindowIsVisible(_ windowID: UInt32, displays: [GridNativeDisplay]? = nativeDisplays()) -> Bool {
    let spaces = AeroGridCopyWindowSpaces(windowID) as? [NSNumber] ?? []
    return displays?.contains { display in spaces.contains { $0.uint64Value == display.current } } == true
}

@MainActor func gridActivateUndiscoveredNativeWindow(_ windowID: UInt32, monitor: MonitorInfo) async throws {
    let spaces = AeroGridCopyWindowSpaces(windowID) as? [NSNumber] ?? []
    let ids = Set(spaces.map(\.uint64Value))
    guard gridNativeMonitor(windowID: windowID)?.monitorId_oneBased == monitor.monitorId_oneBased,
          let display = nativeDisplays()?.first(where: { display in
              display.spaces.contains { ids.contains($0.id) && $0.type == 4 }
          }),
          let destination = display.spaces.first(where: { space in
              space.type == 4 && ids.contains(space.id)
          }) else { throw NSError(domain: "Fullscreen destination is no longer available", code: 1) }
    try await gridNativeSwitch(display: display, destination: destination.id, monitor: monitor)
}
@MainActor func gridNativeWorkspaceMonitors(displays: [GridNativeDisplay]? = nativeDisplays()) -> [String: Int] {
    var result: [String: Int] = [:]
    for ws in Workspace.all {
        for window in ws.macOsNativeFullscreenWindowsContainer.allLeafWindowsRecursive {
            if let id = gridNativeMonitor(window, displays: displays)?.monitorId_oneBased { result[ws.name] = id }
        }
    }
    return result
}

@MainActor func gridNativeCheck(_ workspace: Workspace, monitor: MonitorInfo) throws {
    if isUnitTest { return }
    let full = workspace.macOsNativeFullscreenWindowsContainer.allLeafWindowsRecursive
    guard !full.isEmpty else { return }
    guard let displays = nativeDisplays() else { throw NSError(domain: "Native Spaces API unavailable", code: 1) }
    let screen = NSScreen.screens[monitor.monitorAppKitNsScreenScreensId - 1]
    let cg = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    let uuid = CGDisplayCreateUUIDFromDisplayID(cg)?.takeRetainedValue()
    let id = uuid.map { CFUUIDCreateString(nil, $0) as String }
    guard let display = displays.first(where: { $0.id == id }) ?? (displays.count == 1 ? displays.first : nil) else { throw NSError(domain: "Cannot match native display", code: 1) }
    for window in full {
        let spaces = AeroGridCopyWindowSpaces(window.windowId) as? [NSNumber] ?? []
        guard spaces.contains(where: { value in display.spaces.contains { $0.id == value.uint64Value } }) else { throw NSError(domain: "Native fullscreen window is on another physical display", code: 1) }
    }
}

@MainActor func gridNativeActivate(_ workspace: Workspace, selected: Window? = nil, normal: Bool = false,
                                   targetMonitor: MonitorInfo? = nil, preferDirectFocus: Bool = false) async throws {
    if isUnitTest { return }
    guard let displays = nativeDisplays(), !displays.isEmpty else { throw NSError(domain: "Native Spaces API unavailable", code: 1) }
    let monitor = targetMonitor ?? workspace.workspaceMonitor
    let screen = NSScreen.screens[monitor.monitorAppKitNsScreenScreensId - 1]
    let cg = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    let uuid = CGDisplayCreateUUIDFromDisplayID(cg)?.takeRetainedValue()
    let displayID = uuid.map { CFUUIDCreateString(nil, $0) as String }
    // macOS uses "Main" when Spaces are shared across displays.
    guard let display = displays.first(where: { $0.id == displayID }) ?? (displays.count == 1 ? displays.first : nil) else { throw NSError(domain: "Cannot match native display", code: 1) }
    if display.spaces.first(where: { $0.id == display.current })?.type == 0 { gridDesktopSpaces[display.id] = display.current }
    let candidate = normal ? nil : (selected ?? gridActivationWindow(workspace))
    let fullscreen = candidate.flatMap { w in workspace.macOsNativeFullscreenWindowsContainer.children.contains(w) ? w : nil }
    let windowSpaces = (fullscreen ?? selected).flatMap { gridWindowSpaceIDs($0.windowId) } ?? []
    let destination: UInt64?
    if fullscreen != nil {
        destination = windowSpaces.first { id in display.spaces.contains { $0.id == id && $0.type == 4 } }
    } else {
        // An explicit normal target may live on a different desktop from the last cached one.
        destination = windowSpaces.first { id in display.spaces.contains { $0.id == id && $0.type == 0 } }
            ?? gridDesktopSpaces[display.id].flatMap { id in display.spaces.contains { $0.id == id && $0.type == 0 } ? id : nil }
            ?? display.spaces.first(where: { $0.type == 0 })?.id
    }
    guard let destination else { throw NSError(domain: "Native fullscreen target isn't available on this display", code: 1) }
    if preferDirectFocus, let window = selected as? MacWindow,
       gridCanFocusTarget(display, destination: destination, windowSpaces: windowSpaces,
                          monitorCount: monitorInfos.count, nativeDisplayCount: displays.count),
       try await gridTryDirectFocus(window, displayID: display.id, destination: destination) {
        return
    }
    try await gridNativeSwitch(display: display, destination: destination, monitor: monitor)
}

func gridHasInterveningSpace(_ display: GridNativeDisplay, destination: UInt64) -> Bool {
    guard let start = display.spaces.firstIndex(where: { $0.id == display.current }),
          let end = display.spaces.firstIndex(where: { $0.id == destination }) else { return false }
    return abs(end - start) > 1
}

/// An explicit target can bypass intermediate Spaces, including the return to a
/// normal window. Never raise a parked window belonging to a different monitor.
func gridCanFocusTarget(_ display: GridNativeDisplay, destination: UInt64, windowSpaces: [UInt64],
                        monitorCount: Int, nativeDisplayCount: Int) -> Bool {
    guard monitorCount == nativeDisplayCount, display.current != destination,
          windowSpaces == [destination],
          let source = display.spaces.first(where: { $0.id == display.current }),
          let target = display.spaces.first(where: { $0.id == destination }) else { return false }
    if target.type == 0 { return source.type == 4 }
    return target.type == 4 && (monitorCount > 1 || gridHasInterveningSpace(display, destination: destination))
}

@MainActor private func gridTryDirectFocus(_ window: MacWindow, displayID: String, destination: UInt64) async throws -> Bool {
    // Activation can select another window of the same app or leave the current Space unchanged.
    let focusJob = window.macAppUnsafe.nativeFocus(window.windowId)
    defer { focusJob?.cancel() }
    for _ in 0..<10 {
        try await Task.sleep(for: .milliseconds(30))
        if nativeDisplays()?.first(where: { $0.id == displayID })?.current == destination {
            try await Task.sleep(for: gridNativeTransitionSettle)
            return nativeDisplays()?.first(where: { $0.id == displayID })?.current == destination
        }
    }
    return false
}

@MainActor func gridNativeFocusSpace(_ space: UInt64) async throws {
    guard let display = nativeDisplays()?.first(where: { $0.spaces.contains { $0.id == space } }),
          let monitor = gridMonitor(displayID: display.id) else { throw NSError(domain: "Native Space unavailable", code: 1) }
    try await gridNativeSwitch(display: display, destination: space, monitor: monitor)
}

@MainActor private func gridNativeSwitch(display: GridNativeDisplay, destination: UInt64, monitor: MonitorInfo) async throws {
    guard display.spaces.contains(where: { $0.id == destination }) else { throw NSError(domain: "Native Space unavailable", code: 1) }
    guard destination != display.current else { return }
    if nativeDisplays()?.count == 1 && monitorInfos.count > 1 {
        throw NSError(domain: "Enable Displays have separate Spaces for independent native fullscreen navigation", code: 1)
    }
    // Retained homes have no AX window to raise. Route both Dock events to
    // the actual screen even if the picker is on a different one.
    let point = monitor.rect.center
    guard let oldPoint = CGEvent(source: nil)?.location else { throw NSError(domain: "Cannot read pointer position", code: 1) }
    var warped = false
    defer {
        // Don't snap back if the user moved the pointer during the transition.
        if warped, let now = CGEvent(source: nil)?.location, abs(now.x - point.x) <= 1, abs(now.y - point.y) <= 1 {
            CGWarpMouseCursorPosition(oldPoint)
        }
    }
    for _ in 0..<display.spaces.count {
        guard let current = nativeDisplays()?.first(where: { $0.id == display.id }),
              let currentIndex = current.spaces.firstIndex(where: { $0.id == current.current }),
              let destinationIndex = current.spaces.firstIndex(where: { $0.id == destination }) else { throw NSError(domain: "Display or Space disappeared during native navigation", code: 1) }
        if current.current == destination { return }
        let direction: Int32 = destinationIndex > currentIndex ? 1 : -1
        if !warped {
            guard CGWarpMouseCursorPosition(point) == .success else { throw NSError(domain: "Cannot target native display", code: 1) }
            warped = true
            try await Task.sleep(for: .milliseconds(30))
            guard let targeted = nativeDisplays()?.first(where: { $0.id == display.id }) else {
                throw NSError(domain: "Display disappeared during native navigation", code: 1)
            }
            if targeted.current == destination { return }
            guard targeted.current == current.current, targeted.spaces.map(\.id) == current.spaces.map(\.id) else {
                throw NSError(domain: "Spaces changed during native navigation", code: 1)
            }
        }
        guard let begin = AeroGridCreateSpaceSwipe(point, direction, false),
              let end = AeroGridCreateSpaceSwipe(point, direction, true) else {
            throw NSError(domain: "Cannot post native space switch", code: 1)
        }
        begin.post(tap: .cgSessionEventTap)
        end.post(tap: .cgSessionEventTap)
        var changed = false
        for _ in 0..<30 {
            try await Task.sleep(for: .milliseconds(30))
            if let now = nativeDisplays()?.first(where: { $0.id == display.id }), now.current != current.current { changed = true; break }
        }
        guard changed else { throw NSError(domain: "macOS did not accept the native Space switch", code: 1) }
        // The current Space changes before Dock finishes its transition. Posting another
        // swipe or raising a window immediately can interrupt that transition.
        try await Task.sleep(for: gridNativeTransitionSettle)
    }
    if nativeDisplays()?.first(where: { $0.id == display.id })?.current == destination { return }
    throw NSError(domain: "Native Space navigation did not reach its target", code: 1)
}

@MainActor func gridNativeVisibleWindows(displays: [GridNativeDisplay]? = nativeDisplays()) -> [String: UInt32] {
    guard let displays else { return [:] }
    var result: [String: UInt32] = [:]
    for ws in Workspace.all {
        for window in ws.macOsNativeFullscreenWindowsContainer.allLeafWindowsRecursive {
            let spaces = AeroGridCopyWindowSpaces(window.windowId) as? [NSNumber] ?? []
            for display in displays where spaces.contains(where: { $0.uint64Value == display.current }) {
                if let monitor = gridNativeMonitor(window, displays: displays)?.monitorId_oneBased { result[String(monitor)] = window.windowId }
            }
        }
    }
    return result
}

@MainActor func gridNormalWindow(_ workspace: Workspace) -> Window? {
    workspace.rootTilingContainer.mostRecentWindowRecursive ?? workspace.floatingWindows.first
}
