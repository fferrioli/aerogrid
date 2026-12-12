import Foundation

/// Owns the logical map; AeroSpace continues to own windows and native Spaces.
public final class DynamicEngine {
    public private(set) var configuration: Configuration
    public private(set) var state: RuntimeState
    public private(set) var observed: Desktop?
    public let backend: Backend
    public var placeRestoreDeadline: Date?
    /// When set, the first sample of a new boot opens automatic place restoration for this long. AeroGrid can
    /// start well after the console login (an automatic login after an update, a later manual launch); its newly
    /// started backend has just gathered every window into the visible workspace either way.
    public var newBootPlaceRestoreInterval: TimeInterval?
    /// The kernel boot session the controller read itself. When set, only a backend reporting this boot can open
    /// the new-boot window, so a backend that fell back to a process-local identifier cannot pass for a reboot.
    public var verifiedBootSession: String?
    private let now: () -> Date
    private var placeWorkspaces: [WindowIdentity: String] = [:]
    private var placeBaselineLoaded = false
    /// Windows a setup or place restoration actually placed in this process; a relaunch return defers to them.
    private var placedByRestoration: Set<WindowIdentity> = []
    private var restoringPlaces = false
    private var relaunchPlaces: [String: RelaunchPlace] = [:]
    private var fullscreenRelaunches: [WindowIdentity: FullscreenPlace] = [:]
    /// Owners last seen with several windows, by the observed time of that sample.
    private var multiwindowRelaunchOwners: [Int32: TimeInterval] = [:]
    private static let relaunchInterval: TimeInterval = 90
    /// The longest gap between two samples that counts in full toward relaunch matching. A longer gap means the
    /// engine was not sampling: a locked or dark session, sleep, a pause or an unavailable backend.
    public static let relaunchSampleGapLimit: TimeInterval = 10
    private var observedTime: TimeInterval = 0
    private var lastSampleAt: Date?

    private struct RelaunchPlace {
        let identity: WindowIdentity
        let card: Space
        let fullscreenHome: String?
        let manuallyEdited: Bool
        /// Observed time, so time the engine could not sample does not expire the place.
        let lastSeen: TimeInterval
    }
    private let store: Store?
    public static let absenceConfirmations = 3
    public static let exitConfirmations = 2
    public static let unknownExitConfirmations = 5
    public static let maxFullscreenPlaces = 32
    /// Consecutive empty-inventory samples ignored as a blackout (10 s at the 2 s poll). Absence of live fullscreen
    /// windows keeps counting meanwhile without removing anything, so when every window really closed the cards go
    /// as soon as the guard ends; a dead owner process ends the blackout at once, since it does not depend on the inventory.
    public static let blackoutLimit = 5
    private var blackoutSamples = 0
    private let isProcessAlive: (Int32) -> Bool
    private var fullscreenSamples: [WindowIdentity: (absent: Int, windowed: Int)] = [:]
    private var fullscreenDisagreements: Set<WindowIdentity> = []
    private var fullscreenReturnFailures: Set<WindowIdentity> = []
    private var fullscreenUnplaced: Set<WindowIdentity> = []
    private var fullscreenDesktops: [WindowIdentity: Desktop] = [:]
    private var plannedExits: [FullscreenExit]?
    private var exitPlanSession: String?
    private var foldIdentityCollisions: Set<String> = []
    private var events: [EngineDiagnosticEvent] = []
    public func consumeEvents() -> [String] { consumeDiagnosticEvents().map(\.legacyDescription) }
    public func consumeDiagnosticEvents() -> [EngineDiagnosticEvent] {
        defer { events.removeAll(keepingCapacity: true) }
        return events
    }
    private func emit(_ kind: EngineDiagnosticEvent.Kind, reason: String? = nil, count: Int? = nil,
                      window: WindowIdentity? = nil, space: String? = nil, display: String? = nil, ordinal: Int? = nil) {
        appendEvent(.init(kind: kind, reason: reason, count: count, window: window, space: space, display: display, ordinal: ordinal))
    }
    private func appendEvent(_ event: EngineDiagnosticEvent) {
        events.append(event)
        if events.count > 200 { events.removeFirst(events.count - 200) }
    }
    private var recoveryNotice: String?
    private var reconcilingTopology = false
    public var map: SpaceMap { state.dynamicMap! }
    private var windows: [WindowInfo] { observed?.windows ?? [] }

    public init(configuration: Configuration, state: RuntimeState = RuntimeState(), backend: Backend, store: Store? = nil, isProcessAlive: @escaping (Int32) -> Bool = { kill($0, 0) == 0 || errno == EPERM }, now: @escaping () -> Date = Date.init) throws {
        self.now = now
        self.isProcessAlive = isProcessAlive
        try configuration.validate()
        self.configuration = configuration; self.state = state; self.backend = backend; self.store = store
        if self.state.dynamicMap == nil {
            try store?.save(state, name: "state-before-dynamic-map.json")
            try store?.save(configuration, name: "config-before-dynamic-map.json")
            var migrated = SpaceMap(configuration: configuration)
            for space in migrated.spaces {
                let keys = ["\(space.id):wide", "\(space.id):vertical", "\(space.id):compact"]
                if let snapshot = keys.compactMap({ state.snapshots[$0] }).first { migrated.layouts[space.id] = snapshot }
            }
            self.state.dynamicMap = migrated
            try persist()
        }
        try upgradeSpatialMap()
        try repairAdaptedGeometryIfNeeded()
        try map.validate()
        observed = state.lastDesktop
    }
    private func upgradeSpatialMap() throws {
        guard map.version < 3, map.pending == nil else { return }
        if let store {
            let backup = store.directory.appendingPathComponent("state-before-spatial-map.json")
            if !FileManager.default.fileExists(atPath: backup.path) { try store.save(state, name: "state-before-spatial-map.json") }
        }
        var next = map
        try next.migrateSpatial(configuration: configuration, desktop: state.lastDesktop)
        state.dynamicMap = next
        try persist()
    }
    public func consumeRecoveryNotice() -> String? {
        defer { recoveryNotice = nil }
        return recoveryNotice
    }
    private func backupBeforeAdaptedRepair() throws {
        guard let store else { return }
        let name = "backups/spatial-repair-\(UUID().uuidString)"
        let directory = store.directory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stored = store.directory.appendingPathComponent("state.json")
        if FileManager.default.fileExists(atPath: stored.path) {
            try FileManager.default.copyItem(at: stored, to: directory.appendingPathComponent("state.json"))
        }
        try store.save(state, name: "\(name)/memory-state.json")
    }
    private func repairAdaptedGeometryIfNeeded() throws {
        var next = map
        let repaired = next.repairAdaptedGeometry()
        guard !repaired.isEmpty else { return }
        // Geometry recovery must not mask another invalid identity or relationship.
        try next.validate()
        try backupBeforeAdaptedRepair()
        let previous = state
        state.dynamicMap = next
        do { try persist() }
        catch { state = previous; throw error }
        emit(.adaptedGeometryRepaired, count: repaired.count)
        recoveryNotice = "Mapa reparado: \(repaired.count) posición(es) adaptada(s). Se conservaron tus ventanas y distribuciones."
    }
    @discardableResult private func editMap<Result>(_ body: (inout SpaceMap) throws -> Result) rethrows -> Result {
        var next = map
        let result = try body(&next)
        state.dynamicMap = next
        return result
    }
    public func persist() throws {
        try map.validate()
        try store?.save(state, name: "state.json")
        guard let router = backend as? FullscreenExitRouting, map.pending == nil, let observed else { return }
        let exits = FullscreenExit.plans(map: map, desktop: observed, previous: fullscreenDesktops)
        guard plannedExits != exits || exitPlanSession != observed.backendSession else { return }
        do {
            try router.planFullscreenExits(exits)
            plannedExits = exits
            exitPlanSession = observed.backendSession
        } catch {
            // The normal confirmed-exit path remains available if the optional hint fails.
            recoveryNotice = "No se pudo preparar la salida de pantalla completa. Se comprobará la ventana al salir."
        }
    }
    public func importVisibleLayouts() throws {
        let desktop = try readDesktop()
        let visible = Set(desktop.visible.values)
        for space in map.spaces where space.nativeWindow == nil && visible.contains(space.workspace) {
            if desktop.displays.count == 1 && desktop.displays.first?.builtin == true && space.preferredRole != "builtin" { continue }
            let saved = try backend.snapshot(workspace: space.workspace)
            editMap { $0.layouts[space.id] = saved }
        }
        sync(desktop); try persist()
    }
    public func updateConfiguration(_ config: Configuration) throws {
        try config.validate()
        // Grid definitions remain the legacy import source. The live map is edited in the organizer.
        guard config.grids == configuration.grids else { throw GridError.invalid("Organize spaces in the map; legacy grid dimensions are no longer used") }
        try store?.save(config, name: "config.json"); configuration = config; try persist()
    }
    private func role(_ display: Display) -> String {
        configuration.role(of: display)
    }
    public func currentSpace(on display: Display, desktop: Desktop? = nil) -> Space? {
        guard let desktop = desktop ?? observed else { return nil }
        return NavigationSelection.current(map: map, display: display, desktop: desktop)
    }
    public func contents(of space: Space, desktop: Desktop? = nil) -> [WindowInfo] {
        guard let desktop = desktop ?? observed else { return [] }
        return NavigationSelection.contents(space, desktop: desktop)
    }
    private func fullscreenPlace(for identity: WindowIdentity) -> FullscreenPlace? {
        let place = fullscreenRelaunches[identity] ?? map.fullscreenPlaces?.first { $0.space.nativeWindow == identity }
        guard let place, map.spaces.contains(where: { $0.workspace == place.space.workspace }) else { return nil }
        return place
    }
    private func readDesktop() throws -> Desktop {
        var desktop = try backend.desktop()
        fullscreenDisagreements.formIntersection(map.fullscreens.map(\.identity))
        desktop.windows = desktop.windows?.map { window in
            let link = map.fullscreens.first { $0.identity == window.identity }
            guard link != nil || fullscreenPlace(for: window.identity) != nil else { return window }
            guard !window.nativeFullscreen, window.nativeSpace == "fullscreen" else {
                if link != nil { fullscreenDisagreements.remove(window.identity) }
                return window
            }
            if let link, fullscreenDisagreements.insert(window.identity).inserted {
                emit(.fullscreenDoubt, reason: "disagree", window: window.identity, space: link.spaceID)
            }
            var adjusted = window
            adjusted.nativeFullscreen = true
            adjusted.nativeMonitor = window.nativeMonitor ?? window.monitor
            return adjusted
        }
        return desktop
    }
    private func sync(_ desktop: Desktop) {
        let previous = observed
        observed = desktop
        // A picker/gesture activation may be the last observation before
        // fullscreen ends. Keep the actual host, including its stable ID.
        for link in map.fullscreens {
            guard let window = desktop.windows?.first(where: { $0.identity == link.identity }),
                  window.nativeFullscreen, window.nativeMonitor != nil else { continue }
            fullscreenDesktops[window.identity] = desktop
        }
        if map.version >= 3 {
            for index in map.spaces.indices where map.spaces[index].isDormant {
                let space = map.spaces[index]
                let members = desktop.windows?.filter { $0.workspace == space.workspace } ?? []
                if space.hiddenFullscreenHome == true {
                    // Fullscreen windows and the underlying visible workspace do not occupy this card.
                    guard members.contains(where: { window in
                        !window.nativeFullscreen && window.nativeSpace != "fullscreen" && window.nativeSpace != "unknown"
                            && !map.fullscreens.contains { $0.identity == window.identity }
                    }) else { continue }
                } else {
                    guard !members.isEmpty || desktop.visible.values.contains(space.workspace) else { continue }
                }
                var next = map
                if !next.fits(space.rect, board: space.board, excluding: [space.id]) {
                    let occupied = next.spaces.filter { $0.board == space.board && !$0.isDormant && $0.id != space.id }.map(\.rect)
                    next.spaces[index].rect = SpacePlacement.nearestVacancy(near: space.rect, occupied: occupied, width: space.rect.width, height: space.rect.height)
                }
                let wakingWindow = members.first(where: { $0.id == desktop.focusedWindow }) ?? members.first
                let reason: String
                if let wakingWindow { reason = wakingWindow.floating ? "floating-window" : "window" }
                else { reason = "visible" }
                emit(.spaceWoken, reason: reason, window: wakingWindow?.identity, space: space.id)
                next.spaces[index].dormant = false
                next.spaces[index].hiddenFullscreenHome = nil
                next.spaces[index].foldedRect = wakingWindow.flatMap { _ in
                    wakePosition(for: space, desktop: desktop, previous: previous)
                }
                state.dynamicMap = next
            }
        }
        for display in desktop.displays {
            if let space = currentSpace(on: display, desktop: desktop) {
                editMap { $0.cursors[display.id] = space.id }
                if desktop.displays.count > 1 && !reconcilingTopology { editMap { $0.connectedCursors[display.id] = space.id } }
            }
        }
        state.lastDesktop = desktop
    }
    private func wakePosition(for space: Space, desktop: Desktop, previous: Desktop?) -> SpaceRect? {
        guard map.initialized == true, space.hiddenFullscreenHome != true,
              desktop.displays.count == 1, let display = desktop.displays.first else { return nil }
        let active = map.projectedSpaces(combined: true).filter { !$0.isDormant }
        let occupied = active.map(\.rect)
        let remembered = space.foldedRect ?? space.rect
        if !occupied.contains(where: { $0.overlaps(remembered) }),
           occupied.contains(where: { $0.sharesEdge(with: remembered) }) {
            return remembered
        }
        // The backend may already show the waking workspace (e.g. an app rule routed
        // a popup there). Use the prior visible card as the anchor, while it is still known.
        let prior = previous.flatMap { old -> Space? in
            guard let sameDisplay = old.displays.first(where: { $0.id == display.id }) else { return nil }
            return currentSpace(on: sameDisplay, desktop: old)
        }
        let anchor = active.first { $0.id == prior?.id }
            ?? active.first { $0.id == map.cursors[display.id] }
            ?? active.first
        guard let anchor else { return nil }
        return SpacePlacement.nearestVacancy(near: anchor.rect, occupied: occupied,
                                             width: remembered.width, height: remembered.height)
    }
    private func snapshot(_ space: Space) throws -> LayoutSnapshot { try LayoutSnapshot(json: backend.snapshot(workspace: space.workspace)) }
    private func hasWindowMovedOut(of space: Space) -> Bool {
        windows.contains {
            !$0.nativeFullscreen && $0.nativeSpace != "fullscreen"
                && $0.workspace != space.workspace && placeWorkspaces[$0.identity] == space.workspace
        }
    }
    private func capturePlaceTemplate(_ space: Space, layout: LayoutSnapshot?, preservingContractions: Bool) {
        guard !windows.isEmpty, space.hiddenFullscreenHome != true else { return }
        let preserveContraction = preservingContractions && !hasWindowMovedOut(of: space)
        let captured: PlaceTemplate?
        if let identity = space.nativeWindow {
            guard map.fullscreens.contains(where: { $0.spaceID == space.id && $0.homeID == space.id && $0.identity == identity }) else {
                editMap { $0.placeTemplates?.removeValue(forKey: space.id) }
                return
            }
            guard let window = windows.first(where: { $0.identity == identity && $0.nativeFullscreen }), !window.bundleID.isEmpty else {
                if !preserveContraction { editMap { $0.placeTemplates?.removeValue(forKey: space.id) } }
                return
            }
            let ownHomes = Set(map.fullscreens.filter { $0.spaceID == $0.homeID }.map(\.identity))
            let ordinal = windows.filter {
                $0.nativeFullscreen && $0.bundleID == window.bundleID && ownHomes.contains($0.identity) && $0.id < window.id
            }.count
            captured = .fullscreen(slot: TemplateSlot(bundleID: window.bundleID, ordinal: ordinal), capturedAt: Date())
        } else {
            captured = layout.flatMap { PlaceTemplate.capture(snapshot: $0, windows: windows, now: Date()) }
        }
        guard let captured else {
            if !preserveContraction { editMap { $0.placeTemplates?.removeValue(forKey: space.id) } }
            return
        }
        if let previous = map.placeTemplates?[space.id] {
            if preserveContraction && space.nativeWindow == nil {
                let oldBundles = previous.slots.reduce(into: [String: Int]()) { $0[$1.bundleID, default: 0] += 1 }
                let newBundles = captured.slots.reduce(into: [String: Int]()) { $0[$1.bundleID, default: 0] += 1 }
                if captured.slots.count < previous.slots.count && newBundles.allSatisfy({ $0.value <= oldBundles[$0.key, default: 0] }) { return }
            }
            // Keep idle refreshes stable instead of changing only the capture timestamp.
            if previous.version == captured.version && previous.tree == captured.tree && previous.floating == captured.floating && previous.fullscreen == captured.fullscreen { return }
        }
        editMap {
            if $0.placeTemplates == nil { $0.placeTemplates = [:] }
            $0.placeTemplates?[space.id] = captured
        }
    }
    private func captureVisibleLayouts(spaceIDs: Set<String>? = nil) throws {
        guard !windows.isEmpty else { return }
        // A launch workspace is provisional while a saved place elsewhere is still unfulfilled.
        // Capturing it would make the matcher reserve those windows there on a later manual restore.
        // A source with a live departure is being rebuilt, so its old slots cannot reserve the destination's windows.
        let movedOut = Set(map.spaces.filter { hasWindowMovedOut(of: $0) }.map(\.id))
        let targets = placeTargets(automatic: false).filter { !movedOut.contains($0.spaceID) }
        let provisional = Set(placeAssignments(automatic: false, targets: targets).compactMap { assignment -> String? in
            guard let window = windows.first(where: { $0.identity == assignment.window }),
                  let target = map.spaces.first(where: { $0.id == assignment.spaceID }),
                  window.workspace != target.workspace else { return nil }
            return window.workspace
        })
        // Inactive boards need the same accurate diagrams as the visible destination.
        for space in map.spaces where space.nativeWindow == nil && (!contents(of: space).isEmpty || movedOut.contains(space.id)) && (spaceIDs?.contains(space.id) ?? true) {
            let json = try backend.snapshot(workspace:space.workspace)
            if !provisional.contains(space.workspace) {
                capturePlaceTemplate(space, layout: try LayoutSnapshot(json: json), preservingContractions: true)
            }
            if let previous = map.layouts[space.id] {
                if previous == json { continue }
                if let before = try? LayoutSnapshot(json: previous),
                   let current = try? LayoutSnapshot(json: json), before == current { continue }
            }
            editMap { $0.layouts[space.id] = json }
        }
        for space in map.spaces where space.nativeWindow != nil && (spaceIDs?.contains(space.id) ?? true) {
            capturePlaceTemplate(space, layout: nil, preservingContractions: true)
        }
    }
    private func rememberPlaceWorkspaces(_ inventory: [WindowInfo]) {
        placeWorkspaces = Dictionary(uniqueKeysWithValues: inventory.map { ($0.identity, $0.workspace) })
    }
    private func recordUserPlaced(_ identities: [WindowIdentity]) {
        guard var restoration = map.placeRestore else { return }
        for identity in identities where identity.boot == restoration.boot && !restoration.userPlaced.contains(identity) {
            restoration.userPlaced.append(identity)
        }
        editMap { $0.placeRestore = restoration }
    }
    private func trackPlaceMovement(_ desktop: Desktop, inferUserPlacement: Bool) {
        let inventory = desktop.windows ?? []
        // An empty first sample still records its boot, so a window opened much later is not a new boot.
        guard let boot = inventory.first?.boot ?? desktop.windowHomes?.first?.boot ?? desktop.bootSession else { return }
        if map.placeRestore?.boot == boot {
            // A restart inside the window opened for this boot continues it instead of losing the remainder.
            if newBootPlaceRestoreInterval != nil, let until = map.placeRestore?.automaticUntil,
               placeRestoreDeadline.map({ $0 < until }) ?? true {
                placeRestoreDeadline = until
            }
        } else {
            // Only a recorded, current-format marker from another boot proves a new boot. A missing marker (clean
            // install or an older build) or a legacy kern.boottime marker can belong to this same session.
            // The late window only replaces an expired login window; it never extends one still open.
            let previous = map.placeRestore?.boot
            let provenNewBoot = (previous.map { Int64($0) == nil } ?? false)
                && (verifiedBootSession.map { $0 == boot } ?? true)
            let loginWindowOpen = placeRestoreDeadline.map { now() < $0 } ?? false
            let deadline = newBootPlaceRestoreInterval.flatMap {
                provenNewBoot && !loginWindowOpen ? now().addingTimeInterval($0) : nil
            }
            editMap { $0.placeRestore = PlaceRestoreState(boot: boot, automaticUntil: deadline) }
            if let deadline, placeRestoreDeadline.map({ $0 < deadline }) ?? true { placeRestoreDeadline = deadline }
        }
        guard inferUserPlacement else { return }
        let linked = Set(map.fullscreens.map(\.identity))
        recordUserPlaced(inventory.filter { window in
            // Native fullscreen can be rediscovered in an uncertain workspace. Its reconciliation
            // owns that evidence; only normal windows provide reliable inferred user moves.
            !window.nativeFullscreen && window.nativeSpace != "fullscreen" && !linked.contains(window.identity)
                && (placeWorkspaces[window.identity].map { $0 != window.workspace } ?? false)
        }.map(\.identity))
    }
    private func windowedTemplate(_ template: PlaceTemplate) -> PlaceTemplate {
        var result = template
        result.fullscreen = nil
        return result
    }
    private func placeTargets(automatic: Bool) -> [PlaceTarget] {
        map.spaces.compactMap { space in
            guard let template = map.placeTemplates?[space.id] else { return nil }
            return PlaceTarget(spaceID: space.id, workspace: space.workspace,
                               template: automatic ? template : windowedTemplate(template))
        }
    }
    private func placeAssignments(automatic: Bool, targets: [PlaceTarget]) -> [PlaceAssignment] {
        let restored = Set(map.placeRestore?.restored ?? [])
        let userPlaced = Set(map.placeRestore?.userPlaced ?? [])
        let linked = Set(map.fullscreens.map(\.identity))
        let present = windows.filter { !$0.bundleID.isEmpty }.map {
            CandidateWindow(identity: $0.identity, bundleID: $0.bundleID, workspace: $0.workspace)
        }
        let eligible = Set(windows.filter {
            $0.ruled != true && !linked.contains($0.identity) && !userPlaced.contains($0.identity)
                && !$0.nativeFullscreen && $0.nativeSpace != "fullscreen"
                && (!automatic || !restored.contains($0.identity))
        }.map(\.identity))
        return PlaceMatcher.assign(candidates: present.filter { eligible.contains($0.identity) }, targets: targets, present: present)
    }
    private func applyPlaces(automatic: Bool) throws -> Int {
        let targets = placeTargets(automatic: automatic)
        return try applyPlaceAssignments(placeAssignments(automatic: automatic, targets: targets), targets: targets,
                                         transactional: false, recordSuccess: appendEvent)
    }
    /// Setups propagate failures to the organization transaction; session restoration records them and continues.
    private func applyPlaceAssignments(_ assignments: [PlaceAssignment], targets: [PlaceTarget],
                                       transactional: Bool, recordSuccess: (EngineDiagnosticEvent) -> Void) throws -> Int {
        guard !assignments.isEmpty else { return 0 }
        var moved = 0
        var affected = Set<String>()
        for assignment in assignments {
            guard let space = map.spaces.first(where: { $0.id == assignment.spaceID }),
                  let window = windows.first(where: { $0.identity == assignment.window }) else { continue }
            // Remember attempts as well as successes so a failing window is never retried automatically.
            editMap {
                if $0.placeRestore?.restored.contains(window.identity) == false {
                    $0.placeRestore?.restored.append(window.identity)
                }
            }
            do {
                if window.workspace != space.workspace {
                    try backend.moveVerified(window: window.identity, workspace: space.workspace)
                    moved += 1
                }
                if assignment.fullscreen { try backend.enterFullscreen(window: window.identity) }
                else { affected.insert(space.id) }
                placedByRestoration.insert(window.identity)
                let event = EngineDiagnosticEvent(kind: .placeRestored, window: window.identity, space: space.id, ordinal: assignment.slot.ordinal)
                recordSuccess(event)
            } catch {
                emit(.placeRestoreFailed, window: window.identity, space: space.id, ordinal: assignment.slot.ordinal)
                if transactional { throw error }
            }
        }
        sync(try readDesktop())
        for space in map.spaces where affected.contains(space.id) && space.nativeWindow == nil {
            guard let template = targets.first(where: { $0.spaceID == space.id })?.template else { continue }
            var mapping: [TemplateSlot: WindowIdentity] = [:]
            var used = Set<WindowIdentity>()
            let members = windows.filter { $0.workspace == space.workspace && !$0.nativeFullscreen && $0.nativeSpace != "fullscreen" }.sorted { $0.id < $1.id }
            for slot in template.slots.sorted(by: { $0.ordinal < $1.ordinal }) {
                guard let window = members.first(where: { $0.bundleID == slot.bundleID && !used.contains($0.identity) }) else { continue }
                mapping[slot] = window.identity
                used.insert(window.identity)
            }
            guard let boot = members.first?.boot, let snapshot = template.instantiate(mapping, boot: boot) else { continue }
            do { try backend.restore(workspace: space.workspace, snapshot: snapshot.json()) }
            catch {
                emit(.placeLayoutFailed, space: space.id)
                if transactional { throw error }
            }
        }
        sync(try readDesktop())
        return moved
    }
    public func makeSetup(name: String) throws -> Setup {
        restoringPlaces = true
        defer { restoringPlaces = false }
        try refresh()
        let spaces = map.spaces.filter {
            !$0.isDormant && ($0.automaticName == false || map.placeTemplates?[$0.id] != nil || !contents(of: $0).isEmpty)
        }.map { space in
            SetupSpace(spaceID: space.id, name: space.name, rect: space.rect, foldedRect: space.foldedRect,
                       boardID: space.boardID, preferredRole: space.preferredRole, workspace: space.workspace,
                       template: map.placeTemplates?[space.id], automaticName: space.automaticName)
        }
        return Setup(name: name, createdAt: now(), spaces: spaces)
    }
    public func applySetup(_ setup: Setup) throws -> SetupApplyResult {
        guard Set(setup.spaces.map(\.spaceID)).count == setup.spaces.count,
              setup.spaces.allSatisfy({ $0.rect.isValid && ($0.foldedRect?.isValid ?? true) }) else {
            throw GridError.invalid("Invalid setup spaces")
        }
        restoringPlaces = true
        defer { restoringPlaces = false }
        var result = SetupApplyResult(moved: 0, missingBundleIDs: [])
        var appliedEvents: [EngineDiagnosticEvent] = []
        try organize("Aplicar setup", recordsUserPlacement: false) {
            try self.positionSetupSpaces(setup.spaces)
            let targets = setup.spaces.compactMap { saved -> PlaceTarget? in
                guard let template = saved.template,
                      let space = self.map.spaces.first(where: { $0.id == saved.spaceID }) else { return nil }
                return PlaceTarget(spaceID: space.id, workspace: space.workspace, template: self.windowedTemplate(template))
            }
            let present = self.windows.filter { !$0.bundleID.isEmpty }.map {
                CandidateWindow(identity: $0.identity, bundleID: $0.bundleID, workspace: $0.workspace)
            }
            let linked = Set(self.map.fullscreens.map(\.identity))
            let eligible = Set(self.windows.filter {
                $0.ruled != true && !linked.contains($0.identity) && !$0.nativeFullscreen && $0.nativeSpace != "fullscreen"
            }.map(\.identity))
            let assignments = PlaceMatcher.assign(candidates: present.filter { eligible.contains($0.identity) },
                                                  targets: targets, present: present)
            result.moved = try self.applyPlaceAssignments(assignments, targets: targets, transactional: true) { appliedEvents.append($0) }
            // Asking the same matcher to reserve all windows now at home reports occupied slots, including ruled ones.
            let current = self.windows.filter { !$0.bundleID.isEmpty }.map {
                CandidateWindow(identity: $0.identity, bundleID: $0.bundleID, workspace: $0.workspace)
            }
            var seen = Set<String>()
            for target in targets {
                let members = current.filter { $0.workspace == target.workspace }
                let occupied = PlaceMatcher.assign(candidates: members, targets: [target], present: members)
                let fulfilled = Set(occupied.map(\.slot))
                let missing = target.template.slots.filter { !fulfilled.contains($0) }
                for slot in missing where seen.insert(slot.bundleID).inserted { result.missingBundleIDs.append(slot.bundleID) }
                let moved = assignments.filter { assignment in
                    assignment.spaceID == target.spaceID && present.first { $0.identity == assignment.window }?.workspace != target.workspace
                }.count
                appliedEvents.append(.init(kind: .setupApplied, space: target.spaceID, moved: moved, missing: missing.count))
            }
        }
        for event in appliedEvents { appendEvent(event) }
        return result
    }
    private func positionSetupSpaces(_ savedSpaces: [SetupSpace]) throws {
        var next = map
        let targetIDs = Set(savedSpaces.map(\.spaceID))
        var placed = next.spaces.filter { !targetIDs.contains($0.id) && !$0.isDormant }
        for saved in savedSpaces {
            let index = next.spaces.firstIndex { $0.id == saved.spaceID }
            var space = index.map { next.spaces[$0] } ?? Space(id: saved.spaceID, name: saved.name,
                row: saved.rect.row, column: saved.rect.column, workspace: saved.workspace, preferredRole: saved.preferredRole)
            if index == nil { space.userCreated = true; space.boardID = saved.boardID }
            if let automatic = saved.automaticName {
                space.automaticName = automatic
                if !automatic {
                    space.name = saved.name
                    space.userCreated = true
                    space.createdForWindow = nil
                }
            }
            space.dormant = false
            space.rect = saved.rect
            let occupied = placed.filter { $0.board == space.board }.map(\.rect)
            if occupied.contains(where: { $0.overlaps(space.rect) }) {
                space.rect = SpacePlacement.nearestVacancy(near: space.rect, occupied: occupied,
                                                         width: space.rect.width, height: space.rect.height)
            }
            space.foldedRect = saved.foldedRect
            if let index { next.spaces[index] = space } else { next.spaces.append(space) }
            placed.append(space)
            if next.placeTemplates == nil { next.placeTemplates = [:] }
            next.placeTemplates?[space.id] = saved.template
        }
        // Reserve the other cards first, so applying a setup never displaces a card outside it.
        let combined = observed?.displays.count == 1
        let projected = next.projectedSpaces(combined: combined)
        var occupied = projected.filter { !targetIDs.contains($0.id) && !$0.isDormant }.compactMap {
            combined ? $0.rect : $0.foldedRect
        }
        for saved in savedSpaces {
            guard let index = next.spaces.firstIndex(where: { $0.id == saved.spaceID }) else { continue }
            let space = next.spaces[index]
            guard var rect = space.foldedRect ?? (combined ? projected.first { $0.id == space.id }?.rect : nil) else { continue }
            if occupied.contains(where: { $0.overlaps(rect) }) {
                rect = SpacePlacement.nearestVacancy(near: rect, occupied: occupied, width: rect.width, height: rect.height)
            }
            next.spaces[index].foldedRect = rect
            occupied.append(rect)
        }
        try next.validate()
        state.dynamicMap = next
    }
    public func restorePlaces() throws -> Int {
        restoringPlaces = true
        defer { restoringPlaces = false }
        var moved = 0
        try organize("Restaurar lugares", recordsUserPlacement: false) {
            moved = try self.applyPlaces(automatic: false)
        }
        return moved
    }
    public func refresh() throws {
        editMap { map in
            let ids = Set(map.spaces.map(\.id))
            map.placeTemplates = map.placeTemplates.map { $0.filter { ids.contains($0.key) } }
        }
        try repairAdaptedGeometryIfNeeded()
        var desktop = try readDesktop()
        if state.migrateBootIdentity(using: desktop) {
            observed = state.lastDesktop
            emit(.bootIdentityMigrated)
            desktop = try readDesktop()
        }
        let before = observed
        guard desktop.windows != nil else { throw GridError.unavailable("Update AeroGrid Backend to enable the dynamic map") }
        let restarted = before?.backendSession != nil && before?.backendSession != desktop.backendSession
        let recovering = restarted || map.pending != nil || blackoutSamples > 0
        // Changes made by fullscreen/topology reconciliation belong to the engine, not the user.
        defer { rememberPlaceWorkspaces(windows) }
        let knownBoot = desktop.bootSession ?? desktop.windows?.first?.boot
        editMap { map in
            map.fullscreenPlaces = map.fullscreenPlaces.map { places in
                Array(places.filter { place in
                    guard let identity = place.space.nativeWindow, fullscreenPlace(for: identity) != nil else { return false }
                    // Positive normal-Space evidence means the window left fullscreen while it was missing:
                    // a later fullscreen entry is new and must not pull the window back to the old card.
                    let leftFullscreen = desktop.windows?.contains { $0.identity == identity && !$0.nativeFullscreen && $0.nativeSpace == "normal" } == true
                    return !leftFullscreen && isProcessAlive(identity.pid) && (knownBoot == nil || identity.boot == knownBoot)
                }.sorted { $0.removedAt > $1.removedAt }.prefix(Self.maxFullscreenPlaces))
            }
        }
        if desktop.windows?.isEmpty == true, before?.windows?.isEmpty == false, blackoutSamples < Self.blackoutLimit {
            let homes = desktop.windowHomes ?? []
            let unobserved = map.fullscreens.filter { link in
                !homes.contains { $0.id == link.identity.id && $0.pid == link.identity.pid && $0.boot == link.identity.boot }
            }
            if unobserved.allSatisfy({ isProcessAlive($0.identity.pid) }) {
                blackoutSamples += 1
                emit(.inventoryBlackout, count: blackoutSamples)
                for link in unobserved {
                    fullscreenSamples[link.identity, default: (0, 0)].absent += 1
                    emit(.fullscreenDoubt, reason: "absent", count: fullscreenSamples[link.identity]?.absent, window: link.identity, space: link.spaceID)
                }
                return
            }
        }
        if blackoutSamples > 0 { emit(.inventoryRecovered, reason: desktop.windows?.isEmpty == true ? "empty" : "populated", count: blackoutSamples) }
        blackoutSamples = 0
        if let pending = map.pending {
            relaunchPlaces.removeAll()
            do {
                try restore(pending.before)
                editMap { $0.pending = nil }
                emit(.organizationRecovery, reason: "restored")
            } catch {
                emit(.organizationRecovery, reason: "failed")
                throw error
            }
        }
        try upgradeSpatialMap()
        if let before, before.topology != desktop.topology { emit(.topologyChanged) }
        if restarted { emit(.backendRestarted) }
        reconcilingTopology = before?.topology != desktop.topology || restarted
        defer { reconcilingTopology = false }
        if restarted, let homes = before?.windowHomes {
            let managed = Set(map.spaces.map(\.workspace))
            try backend.recoverWindowHomes(homes.filter { managed.contains($0.workspace) })
            for space in map.spaces where space.nativeWindow == nil {
                if let saved = map.layouts[space.id], let value = try? LayoutSnapshot(json: saved), value.boot == desktop.windows?.first?.boot {
                    try backend.restore(workspace: space.workspace, snapshot: saved)
                }
            }
        }
        sync(try readDesktop())
        if !placeBaselineLoaded {
            placeBaselineLoaded = true
            // After a controller restart, moves made while it was down still count as the user's, measured against
            // its last snapshot of the same backend session and displays.
            if placeWorkspaces.isEmpty, let before, before.backendSession != nil,
               before.backendSession == desktop.backendSession, before.topology == desktop.topology {
                rememberPlaceWorkspaces(before.windows ?? [])
            }
        }
        trackPlaceMovement(observed ?? desktop, inferUserPlacement: !recovering)
        if restarted || before?.topology != desktop.topology {
            relaunchPlaces.removeAll()
            multiwindowRelaunchOwners.removeAll()
        }
        try reconcileFullscreen(previous: before, initial: desktop)
        recoverLegacyFullscreenGeometry()
        if !restoringPlaces, let deadline = placeRestoreDeadline, now() < deadline {
            _ = try applyPlaces(automatic: true)
        }
        let shouldFold = desktop.displays.count == 1 && desktop.displays[0].builtin
        if shouldFold {
            try foldExternalSpaces()
            editMap { $0.folded = true }
        } else {
            try recomposeUneditedFamilies()
            editMap { map in
                map.folded = false
                for index in map.spaces.indices { map.spaces[index].joinedWhileFolded = nil }
            }
        }
        sync(try readDesktop())
        if map.initialized != true, let actual = observed {
            for display in actual.displays where actual.nativeVisible?[display.monitor] != nil {
                if let target = currentSpace(on: display) { editMap { $0.connectedCursors[display.id] = target.id; $0.cursors[display.id] = target.id } }
            }
        }
        if let before, before.topology != desktop.topology || restarted {
            try restoreDisplayPositions(before: before)
            // A new backend can briefly show an empty default workspace before
            // restoring the user's display cursors. Adopt only surviving ones.
            adoptUnmappedWorkspaces(includingEmpty: true)
        }
        editMap { $0.initialized = true }
        try captureVisibleLayouts()
        reconcilingTopology = false
        sync(try readDesktop())
        let actual = observed ?? desktop
        editMap { map in
            for index in map.spaces.indices {
                let space = map.spaces[index]
                let related = map.families.contains { $0.sourceID == space.id || $0.childIDs.contains(space.id) } || map.fullscreens.contains { $0.homeID == space.id }
                if !space.userCreated && space.nativeWindow == nil && !related && !actual.visible.values.contains(space.workspace)
                    && !(actual.windows ?? []).contains(where: { $0.workspace == space.workspace }) {
                    if !space.isDormant { emit(.spaceDormant, space: space.id) }
                    map.spaces[index].dormant = true
                }
            }
        }
        if desktop.displays.count == 1 {
            let projected = map.projectedSpaces(combined: true)
            editMap { map in
                for index in map.spaces.indices where !map.spaces[index].isDormant && map.spaces[index].foldedRect == nil {
                    map.spaces[index].foldedRect = projected.first { $0.id == map.spaces[index].id }?.rect
                }
            }
        }
        try persist()
        rememberRelaunchPlaces()
    }
    private func recoverLegacyFullscreenGeometry() {
        guard state.legacyFullscreenGeometryResolved != true, observed?.bootSession != nil, map.folded else { return }
        let live = Set(windows.map(\.identity) + (observed?.windowHomes ?? []).map {
            WindowIdentity(id: $0.id, pid: $0.pid, boot: $0.boot)
        })
        let result = editMap { $0.recoverEditedFullscreenPositions(live: live) }
        if result.resolved { state.legacyFullscreenGeometryResolved = true }
        if result.recovered > 0 { emit(.fullscreenPositionsRecovered, count: result.recovered) }
    }
    private func restoreDisplayPositions(before: Desktop) throws {
        guard let desktop = observed else { return }
        let focusedHome = before.windowHomes?.first { $0.id == before.focusedWindow }
        let oldIdentity = before.windows?.first { $0.id == before.focusedWindow }?.identity
            ?? focusedHome.map { WindowIdentity(id: $0.id, pid: $0.pid, boot: $0.boot) }
        if desktop.displays.count == 1 {
            if let oldIdentity, let live = windows.first(where: { $0.identity == oldIdentity }),
               let target = map.spaces.first(where: { $0.nativeWindow == live.identity || ($0.workspace == live.workspace && $0.nativeWindow == nil && !live.nativeFullscreen) }) {
                try show(target, on: desktop.displays[0])
            } else if let id = map.cursors[desktop.displays[0].id], let target = map.spaces.first(where: { $0.id == id }) {
                try show(target, on: desktop.displays[0])
            }
        } else {
            for display in desktop.displays {
                let remembered = map.connectedCursors[display.id].flatMap { id in map.spaces.first { $0.id == id } }
                let fallback = map.spaces.first { $0.preferredRole == role(display) && $0.nativeWindow == nil && !contents(of: $0).isEmpty }
                if let target = remembered ?? fallback {
                    if let native = target.nativeWindow, windows.first(where: { $0.identity == native })?.nativeMonitor != display.monitor { continue }
                    try show(target, on: display)
                }
            }
            if before.topology == desktop.topology, let oldIdentity, windows.contains(where: { $0.identity == oldIdentity }) {
                try backend.focus(window: oldIdentity.id)
            } else if let origin = before.displays.first(where: { $0.monitor == before.focusedMonitor }), let survivor = desktop.displays.first(where: { $0.id == origin.id }) {
                try backend.focus(monitor: survivor.monitor, window: nil)
            }
        }
        sync(try readDesktop())
    }
    private func appWindows() -> [String: [WindowInfo]] {
        Dictionary(grouping: windows.filter { !$0.bundleID.isEmpty }, by: \.bundleID)
    }
    /// Time the engine has actually sampled. Relaunch matching runs on it, so an app that relaunched while the
    /// session was locked or asleep is still recognized at the first sample after the gate reopens.
    private func observedClock() -> TimeInterval {
        let sampleTime = now()
        if let lastSampleAt {
            observedTime += min(max(sampleTime.timeIntervalSince(lastSampleAt), 0), Self.relaunchSampleGapLimit)
        }
        lastSampleAt = sampleTime
        return observedTime
    }
    private func rememberRelaunchPlaces() {
        let observedAt = observedClock()
        relaunchPlaces = relaunchPlaces.filter { observedAt - $0.value.lastSeen < Self.relaunchInterval }
        placedByRestoration.formIntersection(windows.map(\.identity))
        // Ambiguous owners stay excluded while shutdown closes their windows one at a time. A popup or a second
        // window seen earlier than that no longer makes the remaining single window ambiguous.
        multiwindowRelaunchOwners = multiwindowRelaunchOwners.filter {
            isProcessAlive($0.key) && observedAt - $0.value < Self.relaunchInterval
        }
        for (bundle, members) in appWindows() {
            // A replacement is still waiting for the departing instance: keep that instance's card, but a
            // replacement that shows several windows meanwhile is as ambiguous as any other multi-window owner.
            if let pending = relaunchPlaces[bundle], members.contains(where: { $0.pid != pending.identity.pid }) {
                let replacements = members.filter { $0.pid != pending.identity.pid }
                if replacements.count > 1 || replacements.contains(where: hasOtherWindows) {
                    for member in replacements { multiwindowRelaunchOwners[member.pid] = observedAt }
                }
                // A departing instance that shows several windows meanwhile no longer identifies one card.
                let departing = members.filter { $0.pid == pending.identity.pid }
                if departing.count > 1 || departing.contains(where: hasOtherWindows) {
                    multiwindowRelaunchOwners[pending.identity.pid] = observedAt
                    relaunchPlaces.removeValue(forKey: bundle)
                }
                continue
            }
            let ambiguous = members.count > 1 || members.contains { hasOtherWindows($0) }
            if ambiguous { for member in members { multiwindowRelaunchOwners[member.pid] = observedAt } }
            guard !ambiguous, let window = members.first, window.ruled != true,
                  multiwindowRelaunchOwners[window.pid] == nil else {
                relaunchPlaces.removeValue(forKey: bundle)
                continue
            }
            let link = map.fullscreens.first { $0.identity == window.identity }
            let card: Space?
            if let link {
                card = map.spaces.first { $0.id == link.spaceID }
            } else if !window.nativeFullscreen && window.nativeSpace != "fullscreen" {
                card = map.spaces.first { $0.nativeWindow == nil && $0.workspace == window.workspace }
            } else {
                card = nil
            }
            guard let card else {
                relaunchPlaces.removeValue(forKey: bundle)
                continue
            }
            relaunchPlaces[bundle] = RelaunchPlace(identity: window.identity, card: card, fullscreenHome: link?.homeID,
                                                 manuallyEdited: link?.manuallyEdited == true, lastSeen: observedAt)
        }
    }
    private func hasOtherWindows(_ window: WindowInfo) -> Bool {
        observed?.windowHomes?.contains { $0.pid == window.pid && $0.id != window.id } == true
    }
    private func restoreRelaunchPlaces() -> Bool {
        var needsReadback = false
        let observedAt = observedClock()
        let inventory = appWindows()
        for (bundle, place) in relaunchPlaces.sorted(by: { $0.key < $1.key }) {
            guard let members = inventory[bundle], members.contains(where: { $0.pid != place.identity.pid }) else { continue }
            guard observedAt - place.lastSeen < Self.relaunchInterval else {
                relaunchPlaces.removeValue(forKey: bundle)
                continue
            }
            // An updater or a slow quit can keep the departing instance alive after its replacement opens.
            // Wait for it within the same interval instead of giving the card up. Only a windowed card and a
            // windowed replacement can wait: a native fullscreen replacement gets its own card as soon as it
            // is seen, so a later return would only report a place it never reached.
            if isProcessAlive(place.identity.pid) || members.contains(where: { $0.pid == place.identity.pid }) {
                let replacements = members.filter { $0.pid != place.identity.pid }
                if place.fullscreenHome != nil
                    || replacements.contains(where: { $0.nativeFullscreen || $0.nativeSpace == "fullscreen" }) {
                    relaunchPlaces.removeValue(forKey: bundle)
                }
                continue
            }
            relaunchPlaces.removeValue(forKey: bundle)
            guard members.count == 1, let window = members.first else { continue }
            let sampleTime = now()
            let homeID = place.fullscreenHome ?? place.card.id
            // A setup or a manual restore that already placed the replacement while it waited has the last word.
            guard window.boot == place.identity.boot, window.ruled != true, !hasOtherWindows(window),
                  multiwindowRelaunchOwners[window.pid].map({ observedAt - $0 < Self.relaunchInterval }) != true,
                  map.placeRestore?.userPlaced.contains(window.identity) != true,
                  !placedByRestoration.contains(window.identity),
                  !map.fullscreens.contains(where: { $0.identity == window.identity }),
                  let home = map.spaces.first(where: { $0.id == homeID && $0.workspace == place.card.workspace
                      && $0.nativeWindow == nil }),
                  place.fullscreenHome != nil || home.hiddenFullscreenHome != true else { continue }

            if window.nativeFullscreen || window.nativeSpace == "fullscreen" {
                guard place.fullscreenHome != nil else { continue }
                var card = place.card.id == home.id ? home : place.card
                card.nativeWindow = window.identity
                fullscreenRelaunches[window.identity] = FullscreenPlace(space: card, manuallyEdited: place.manuallyEdited,
                                                                       removedAt: sampleTime)
                needsReadback = true
                continue
            }

            // A verified move keeps the replacement out of the temporary launch workspace before folding.
            guard window.nativeSpace == nil || window.nativeSpace == "normal" else { continue }
            do {
                let moved = try restoreWindowedRelaunch(window, place: place, home: home)
                needsReadback = needsReadback || moved
            } catch {
                emit(.placeRelaunchFailed, reason: "windowed", window: window.identity, space: place.card.id)
            }
        }
        return needsReadback
    }
    private func restoreWindowedRelaunch(_ window: WindowInfo, place: RelaunchPlace, home: Space) throws -> Bool {
        var target = home
        var next = map
        if place.card.id != home.id {
            // The old fullscreen card shared a backend workspace. Its windowed replacement needs
            // a private workspace so it can occupy exactly the same independent grid position.
            target = place.card
            target.workspace = SpaceMap.derivedIdentity(sourceID: target.id, component: "windowed-relaunch").workspace
            target.sourceID = nil
            target.nativeWindow = nil
            guard !next.spaces.contains(where: { $0.id == target.id || $0.workspace == target.workspace }),
                  observed?.windowHomes?.contains(where: { $0.workspace == target.workspace }) != true else { throw GridError.stale }
            target = availableCardPosition(target)
            next.spaces.append(target)
        } else if target.isDormant, let index = next.spaces.firstIndex(where: { $0.id == target.id }) {
            target = availableCardPosition(target)
            next.spaces[index] = target
        }
        try next.validate()
        if window.workspace != target.workspace {
            try backend.moveVerified(window: window.identity, workspace: target.workspace)
        }
        if next.placeRestore?.restored.contains(window.identity) == false {
            next.placeRestore?.restored.append(window.identity)
        }
        state.dynamicMap = next
        emit(.placeRelaunched, reason: "windowed", window: window.identity, space: target.id)
        return window.workspace != target.workspace
    }
    private func availableCardPosition(_ card: Space) -> Space {
        var result = card
        let occupied = map.spaces.filter { !$0.isDormant && $0.id != card.id }
        let board = occupied.filter { $0.board == card.board }.map(\.rect)
        if board.contains(where: { $0.overlaps(card.rect) }) {
            result.rect = SpacePlacement.nearestVacancy(near: card.rect, occupied: board, width: card.rect.width, height: card.rect.height)
        }
        if let folded = card.foldedRect {
            let adapted = occupied.compactMap(\.foldedRect)
            if adapted.contains(where: { $0.overlaps(folded) }) {
                result.foldedRect = SpacePlacement.nearestVacancy(near: folded, occupied: adapted, width: folded.width, height: folded.height)
            }
        }
        result.dormant = false
        return result
    }
    private func adoptUnmappedWorkspaces(includingEmpty: Bool) {
        guard let desktop = observed else { return }
        // Known fullscreen windows keep their mapped home even if the inventory reports another workspace.
        let linked = Set(map.fullscreens.map(\.identity))
        let reservedExits = Set(map.fullscreens.filter { $0.manuallyEdited && $0.spaceID != $0.homeID }.map(FullscreenExit.workspace))
        let discoverable = windows.filter { fullscreenPlace(for: $0.identity) == nil && (!$0.nativeFullscreen || !linked.contains($0.identity)) }
        var candidates = Set(discoverable.map(\.workspace))
        if includingEmpty { candidates.formUnion(desktop.visible.values) }
        candidates.subtract(reservedExits)
        for workspace in candidates.sorted() where !map.spaces.contains(where: { $0.workspace == workspace }) {
            guard workspace.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { continue }
            let window = discoverable.first { $0.workspace == workspace }
            let display = desktop.displays.first { $0.monitor == (window?.nativeMonitor ?? window?.monitor) }
                ?? desktop.displays.first { desktop.visible[$0.monitor] == workspace }
                ?? desktop.displays.first { $0.monitor == desktop.focusedMonitor } ?? desktop.displays.first
            let preferredRole = display.map(role) ?? "builtin"
            let anchor = display.flatMap { currentSpace(on: $0) }.flatMap { desktop.displays.count == 1 || $0.board == preferredRole ? $0 : nil }
                ?? map.spaces.last { $0.board == preferredRole && !$0.isDormant }
                ?? map.spaces.last { $0.board == preferredRole } ?? map.spaces.last!
            var boardAnchor = anchor
            boardAnchor.boardID = preferredRole
            let position = map.vacant(near: boardAnchor)
            let name = workspace.allSatisfy(\.isNumber) ? (window?.appName ?? "Espacio") : workspace
            var space = Space(name: name, row: position.row, column: position.column, workspace: workspace, preferredRole: preferredRole)
            if desktop.displays.count == 1 {
                let projected = map.projectedSpaces(combined: true).filter { !$0.isDormant }
                let origin = projected.first { $0.id == anchor.id }?.rect ?? anchor.rect
                space.foldedRect = SpacePlacement.nearestVacancy(near: origin, occupied: projected.map(\.rect))
            }
            emit(.spaceAdopted, space: space.id)
            editMap { $0.spaces.append(space) }
        }
    }
    private func markEdited(_ id: String) {
        editMap { map in
            for i in map.families.indices where map.families[i].sourceID == id || map.families[i].childIDs.contains(id) { map.families[i].manuallyEdited = true }
            for i in map.fullscreens.indices {
                if map.fullscreens[i].spaceID == id { map.fullscreens[i].manuallyEdited = true }
                if map.fullscreens[i].homeID == id { map.fullscreens[i].homeEdited = true }
            }
        }
    }
    private func exclusiveSpace(home: Space, window: WindowInfo) throws -> Space {
        let position = map.vacant(near: home)
        for suffix in 0...4096 {
            let component = "native-\(window.boot)-\(window.pid)-\(window.id)-\(suffix)"
            let identity = SpaceMap.derivedIdentity(sourceID: home.id, component: component)
            guard !map.spaces.contains(where: { $0.id == identity.id }) else { continue }
            var exclusive = Space(id: identity.id, name: "\(home.name) · \(window.appName)", row: position.row, column: position.column,
                                  workspace: home.workspace, preferredRole: home.preferredRole)
            exclusive.preferredDisplay = home.preferredDisplay; exclusive.nativeWindow = window.identity; exclusive.sourceID = home.id
            return exclusive
        }
        throw GridError.invalid("No se pudo asignar una identidad al fullscreen")
    }
    private func returnRememberedFullscreens(failedReturns: inout Set<WindowIdentity>) -> Bool {
        var returned = false
        for window in windows where window.nativeFullscreen && !map.fullscreens.contains(where: { $0.identity == window.identity }) {
            guard !failedReturns.contains(window.identity), let place = fullscreenPlace(for: window.identity),
                  window.workspace != place.space.workspace else { continue }
            do {
                try backend.moveFullscreen(window: window.identity, workspace: place.space.workspace)
                fullscreenReturnFailures.remove(window.identity)
                emit(.fullscreenReturn, window: window.identity, space: place.space.id)
                returned = true
            } catch {
                failedReturns.insert(window.identity)
                if fullscreenReturnFailures.insert(window.identity).inserted {
                    emit(.fullscreenReturnFailed, window: window.identity, space: place.space.id)
                }
            }
        }
        return returned
    }
    private func reconcileFullscreen(previous: Desktop?, initial: Desktop) throws {
        let rememberedIdentities = Set((map.fullscreenPlaces ?? []).compactMap { place -> WindowIdentity? in
            guard let identity = place.space.nativeWindow, fullscreenPlace(for: identity) != nil else { return nil }
            return identity
        })
        fullscreenReturnFailures.formIntersection(rememberedIdentities)
        fullscreenUnplaced.formIntersection(Set(windows.map(\.identity)))
        var failedReturns: Set<WindowIdentity> = []
        if returnRememberedFullscreens(failedReturns: &failedReturns) { sync(try readDesktop()) }
        // Entries are matched by owner and boot, not a reusable window number alone.
        for link in map.fullscreens {
            guard let space = map.spaces.first(where: { $0.id == link.spaceID }) else { continue }
            let deferred = observed?.windowHomes?.contains { $0.id == link.identity.id && $0.pid == link.identity.pid && $0.boot == link.identity.boot } == true
            if deferred && !windows.contains(where: { $0.id == link.identity.id }) { fullscreenSamples[link.identity, default: (0, 0)].absent = 0; continue }
            if let window = windows.first(where: { $0.identity == link.identity }), window.nativeFullscreen {
                fullscreenSamples[link.identity] = (0, 0)
                if link.spaceID == link.homeID, windows.contains(where: { $0.workspace == space.workspace && $0.identity != window.identity && !$0.nativeFullscreen }) {
                    let exclusive = try exclusiveSpace(home: space, window: window)
                    editMap { map in
                        if let i = map.spaces.firstIndex(where: { $0.id == space.id }) { map.spaces[i].nativeWindow = nil }
                        if let i = map.fullscreens.firstIndex(where: { $0.spaceID == link.spaceID }) { map.fullscreens[i].spaceID = exclusive.id }
                        map.spaces.append(exclusive)
                    }
                }
                continue
            }
            var samples = fullscreenSamples[link.identity, default: (0, 0)]
            if let window = windows.first(where: { $0.identity == link.identity }) {
                samples.absent = 0; samples.windowed += 1
                fullscreenSamples[link.identity] = samples
                let unknown = window.nativeSpace != nil && window.nativeSpace != "normal"
                let confirmations = unknown ? Self.unknownExitConfirmations : Self.exitConfirmations
                // A successful backend handoff has independent ownership and
                // normal-Space evidence in the two reads of this refresh.
                let handedOff = link.manuallyEdited && link.spaceID != link.homeID && window.nativeSpace == "normal"
                    && window.workspace == FullscreenExit.workspace(for: link)
                    && initial.windows?.contains(where: {
                        $0.identity == link.identity && $0.workspace == window.workspace && !$0.nativeFullscreen && $0.nativeSpace == "normal"
                    }) == true
                if samples.windowed < confirmations && !handedOff {
                    let kind = unknown ? "windowed-unknown" : "windowed"
                    emit(.fullscreenDoubt, reason: kind, count: samples.windowed, window: link.identity, space: link.spaceID)
                    continue
                }
                emit(.fullscreenExit, window: link.identity, space: link.spaceID)
            } else {
                samples.windowed = 0
                let boot = observed?.bootSession ?? windows.first?.boot
                let bootChanged = boot.map { $0 != link.identity.boot } ?? false
                let alive = isProcessAlive(link.identity.pid)
                if alive && !bootChanged {
                    samples.absent += 1
                    fullscreenSamples[link.identity] = samples
                    if samples.absent < Self.absenceConfirmations {
                        emit(.fullscreenDoubt, reason: "absent", count: samples.absent, window: link.identity, space: link.spaceID)
                        continue
                    }
                    editMap { map in
                        var places = map.fullscreenPlaces ?? []
                        places.removeAll { $0.space.nativeWindow == link.identity }
                        places.append(FullscreenPlace(space: space, manuallyEdited: link.manuallyEdited, removedAt: Date()))
                        map.fullscreenPlaces = Array(places.sorted { $0.removedAt > $1.removedAt }.prefix(Self.maxFullscreenPlaces))
                    }
                }
                let reason: String
                if bootChanged { reason = "boot" }
                else if alive { reason = "closed" }
                else { reason = "process-exit" }
                emit(.fullscreenRemoved, reason: reason, window: link.identity, space: link.spaceID)
            }
            fullscreenSamples.removeValue(forKey: link.identity)
            fullscreenDisagreements.remove(link.identity)
            if let window = windows.first(where: { $0.identity == link.identity }) {
                if link.manuallyEdited, link.spaceID != link.homeID {
                    try detachAfterFullscreen(window, link: link, space: space, previous: fullscreenDesktops[link.identity] ?? previous)
                } else if link.homeEdited != true, let original = link.original, original.boot == window.boot,
                          let home = map.spaces.first(where: { $0.id == link.homeID }) {
                    try backend.restore(workspace: home.workspace, snapshot: original.json())
                }
            }
            fullscreenDesktops.removeValue(forKey: link.identity)
            editMap { map in
                map.fullscreens.removeAll { $0.spaceID == link.spaceID }
                if link.spaceID == link.homeID {
                    if let i = map.spaces.firstIndex(where: { $0.id == link.homeID }) { map.spaces[i].nativeWindow = nil }
                } else if !link.manuallyEdited || !windows.contains(where: { $0.identity == link.identity }) {
                    map.spaces.removeAll { $0.id == link.spaceID }; map.layouts.removeValue(forKey: link.spaceID)
                }
            }
        }
        sync(try readDesktop())
        defer { fullscreenRelaunches.removeAll() }
        if restoreRelaunchPlaces() { sync(try readDesktop()) }
        if returnRememberedFullscreens(failedReturns: &failedReturns) { sync(try readDesktop()) }
        adoptUnmappedWorkspaces(includingEmpty: previous == nil || !reconcilingTopology)
        for window in windows where window.nativeFullscreen && !map.fullscreens.contains(where: { $0.identity == window.identity }) {
            guard !failedReturns.contains(window.identity) else { continue }
            let remembered = fullscreenPlace(for: window.identity)
            guard remembered == nil || remembered?.space.workspace == window.workspace else { continue }
            guard let home = map.spaces.first(where: { $0.workspace == window.workspace && $0.nativeWindow == nil }) else {
                if let owner = map.spaces.first(where: { $0.workspace == window.workspace }),
                   fullscreenUnplaced.insert(window.identity).inserted {
                    emit(.fullscreenUnplaced, window: window.identity, space: owner.id)
                }
                continue
            }
            let original = try snapshot(home)
            let ownHome = remembered?.space.id == home.id
            let shared = home.hiddenFullscreenHome == true || (remembered != nil && !ownHome)
                || windows.contains { $0.workspace == window.workspace && $0.identity != window.identity }
            var exclusive = home
            if shared {
                exclusive = try exclusiveSpace(home: home, window: window)
            }
            if let remembered, shared {
                let generated = exclusive
                exclusive = remembered.space
                if map.spaces.contains(where: { $0.id == exclusive.id }) { exclusive.id = generated.id }
                exclusive.workspace = home.workspace; exclusive.sourceID = home.id
            }
            if !ownHome || shared {
                exclusive = availableCardPosition(exclusive)
            }
            exclusive.nativeWindow = window.identity
            fullscreenReturnFailures.remove(window.identity)
            fullscreenUnplaced.remove(window.identity)
            fullscreenDesktops[window.identity] = observed
            emit(remembered == nil ? .fullscreenCreated : .fullscreenRestored, window: window.identity, space: exclusive.id)
            editMap { map in
                if shared { map.spaces.append(exclusive) }
                else if let i = map.spaces.firstIndex(where: { $0.id == home.id }) { map.spaces[i] = exclusive }
                map.fullscreens.append(FullscreenLink(spaceID: exclusive.id, homeID: home.id, identity: window.identity, original: original, manuallyEdited: remembered?.manuallyEdited ?? false))
                map.fullscreenPlaces?.removeAll { $0.space.nativeWindow == window.identity }
            }
        }
        for (identity, place) in fullscreenRelaunches {
            let card = map.fullscreens.first { $0.identity == identity }
            emit(card == nil ? .placeRelaunchFailed : .placeRelaunched, reason: "fullscreen",
                 window: identity, space: card?.spaceID ?? place.space.id)
        }
        sync(try readDesktop())
    }
    private func detachAfterFullscreen(_ window: WindowInfo, link: FullscreenLink, space: Space, previous: Desktop?) throws {
        guard let desktop = observed, let index = map.spaces.firstIndex(where: { $0.id == space.id }) else { throw GridError.stale }
        let reserved = FullscreenExit.workspace(for: link)
        let handedOff = window.workspace == reserved && !map.spaces.contains(where: { $0.workspace == reserved })
        let oldHost = previous?.displays.first { previous?.nativeVisible?[$0.monitor] == window.id }
        let host = desktop.displays.first { handedOff && desktop.visible[$0.monitor] == reserved }
            ?? desktop.displays.first { $0.id == oldHost?.id }
        var card = space
        card.workspace = handedOff ? reserved : "grid-space-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        card.nativeWindow = nil
        card.sourceID = nil
        card.userCreated = true
        if let host, desktop.displays.count > 1 {
            // The native card may have been visiting from a sibling's board.
            // Keep it on the exit display even after it becomes hidden again.
            if card.board != role(host) {
                if let previous, let oldHost {
                    let boards = DisplayBoards(map: map, configuration: configuration, desktop: previous)
                    card.rect = boards.spaces(on: oldHost).first { $0.id == card.id }?.rect ?? card.rect
                }
                card.boardID = role(host)
                card.foldedRect = nil
            }
            card.preferredRole = role(host)
            card.preferredDisplay = host.id
            card = availableCardPosition(card)
        }
        if !handedOff { try backend.moveVerified(window: window.identity, workspace: card.workspace) }
        editMap { $0.spaces[index] = card }
        if !handedOff, let host, let oldHost, desktop.nativeVisible?[host.monitor] == nil,
           desktop.visible[host.monitor] == previous?.visible[oldHost.monitor] {
            do { try show(card, on: host, replayLayout: false) }
            catch {
                emit(.fullscreenReturnFailed, reason: "activation", window: window.identity, space: card.id)
                recoveryNotice = "La ventana salió de pantalla completa. Podés abrir su espacio desde el mapa."
            }
        }
    }
    private func foldExternalSpaces() throws {
        let sources = map.spaces.filter { $0.preferredRole != "builtin" && $0.nativeWindow == nil && $0.sourceID == nil && $0.joinedWhileFolded != true }
        foldIdentityCollisions.formIntersection(sources.map(\.id))
        for source in sources {
            guard !map.families.contains(where: { $0.sourceID == source.id }), !contents(of: source).isEmpty else {
                foldIdentityCollisions.remove(source.id)
                continue
            }
            let saved: LayoutSnapshot
            if let json = map.layouts[source.id], let cached = try? LayoutSnapshot(json: json), cached.boot == windows.first?.boot { saved = cached }
            else { saved = try snapshot(source) }
            let identities = Set(contents(of: source).map(\.identity))
            guard let normalTree = saved.tree.retaining(identities, boot: saved.boot) else {
                foldIdentityCollisions.remove(source.id)
                continue
            }
            let blocks = normalTree.blocks
            let derivedIdentities = blocks.dropFirst().indices.map {
                SpaceMap.derivedIdentity(sourceID: source.id, component: "block-\($0)")
            }
            if let collision = derivedIdentities.firstIndex(where: { identity in
                map.spaces.contains { $0.id == identity.id || $0.workspace == identity.workspace }
            }) {
                if foldIdentityCollisions.insert(source.id).inserted {
                    emit(.foldSkipped, reason: "identity-taken", count: collision + 1, space: source.id)
                }
                continue
            }
            foldIdentityCollisions.remove(source.id)
            guard blocks.count > 1 else { continue }
            let before = try checkpoint()
            var next = map
            var childIDs = [source.id]
            var children: [(Space, LayoutSnapshot)] = [(source, saved.block(blocks[0], includeFloating: false))]
            for (index, block) in blocks.dropFirst().enumerated() {
                let position = next.vacant(near: children.last!.0)
                let app = windows.first { block.ids.contains($0.id) }?.appName ?? "Group \(index + 2)"
                let identity = derivedIdentities[index]
                var child = Space(id: identity.id, name: "\(source.name) · \(app)", row: position.row, column: position.column,
                                  workspace: identity.workspace, preferredRole: source.preferredRole)
                child.sourceID = source.id; child.preferredDisplay = source.preferredDisplay
                next.spaces.append(child)
                childIDs.append(child.id); children.append((child, saved.block(block, includeFloating: false)))
            }
            for floating in saved.floating {
                let owners = blocks.indices.filter { index in
                    blocks[index].ids.contains { id in windows.contains { $0.id == id && $0.pid == floating.pid } }
                }
                let destination = owners.count == 1 ? owners[0] : 0
                children[destination].1.floating.append(floating)
            }
            next.families.append(SplitFamily(sourceID: source.id, original: saved, childIDs: childIDs))
            let moves = children.flatMap { child, layout in
                let ids = layout.tree.ids + layout.floating.map(\.id)
                return ids.compactMap { id in windows.first(where: { $0.id == id }).map { WindowHome(id: id, pid: $0.pid, boot: $0.boot, workspace: child.workspace, floating: $0.floating) } }
            }
            next.pending = PendingOrganization(before: before, desiredHomes: moves)
            try next.validate(); state.dynamicMap = next; try persist()
            do {
                for home in moves { try backend.moveVerified(window: WindowIdentity(id: home.id, pid: home.pid, boot: home.boot), workspace: home.workspace) }
                for (child, layout) in children { try backend.restore(workspace: child.workspace, snapshot: layout.json()); editMap { $0.layouts[child.id] = try? layout.json() } }
                editMap { $0.pending = nil }; try persist()
            } catch { try restore(before); editMap { $0.pending = nil }; try persist(); throw error }
            emit(.familyFolded, count: children.count, space: source.id)
            sync(try readDesktop())
        }
    }
    private func recomposeUneditedFamilies() throws {
        for family in map.families where !family.manuallyEdited {
            try reunite(sourceID: family.sourceID, manual: false)
            emit(.familyReunited, count: family.childIDs.count, space: family.sourceID)
        }
    }
    public func makeReunitePreview(sourceID: String) throws -> ReunitePreview {
        try refresh()
        guard let family = map.families.first(where: { $0.sourceID == sourceID }),
              let source = map.spaces.first(where: { $0.id == sourceID }) else { throw GridError.stale }
        let members = map.spaces.filter { family.childIDs.contains($0.id) }.flatMap { contents(of: $0) }
        let owners = Set(members.map(\.identity))
        var result = family.original
        result.tree = result.tree.retaining(owners, boot: result.boot) ?? .root([])
        result.floating = result.floating.filter { owners.contains(WindowIdentity(id: $0.id, pid: $0.pid, boot: result.boot)) }
        let retained = Set(result.tree.ids + result.floating.map(\.id))
        for window in members where !retained.contains(window.id) {
            if window.floating, let space = map.spaces.first(where: { $0.workspace == window.workspace && $0.nativeWindow == nil }),
               let floating = try snapshot(space).floating.first(where: { $0.id == window.id && $0.pid == window.pid }) {
                result.floating.append(floating)
            } else { result.tree.children?.append(LayoutNode(id: window.id, pid: window.pid)) }
        }
        return ReunitePreview(sourceID: sourceID, name: source.name, windows: members, result: result)
    }
    public func reunite(sourceID: String, manual: Bool = true, expectedOwners: Set<WindowIdentity>? = nil) throws {
        guard let family = map.families.first(where: { $0.sourceID == sourceID }), let source = map.spaces.first(where: { $0.id == sourceID }) else { return }
        guard !map.fullscreens.contains(where: { family.childIDs.contains($0.homeID) }) else {
            if manual { throw GridError.invalid("Salí de fullscreen antes de reunir este grupo") }; return
        }
        let workspaces = Set(map.spaces.filter { family.childIDs.contains($0.id) }.map(\.workspace))
        let discovered = Set(windows.map(\.identity))
        if observed?.windowHomes?.contains(where: { workspaces.contains($0.workspace) && !discovered.contains(WindowIdentity(id: $0.id, pid: $0.pid, boot: $0.boot)) }) == true {
            if manual { throw GridError.unavailable("Esperando que macOS vuelva a mostrar las ventanas de este grupo") }; return
        }
        let work = {
            if let expectedOwners {
                let actual = Set(self.map.spaces.filter { family.childIDs.contains($0.id) }.flatMap { self.contents(of: $0) }.map(\.identity))
                guard actual == expectedOwners else { throw GridError.invalid("Las ventanas del grupo cambiaron; abrí la vista previa otra vez") }
            }
            for child in self.map.spaces where family.childIDs.contains(child.id) {
                for window in self.contents(of: child) { try self.backend.moveVerified(window: window.identity, workspace: source.workspace) }
            }
            if family.original.boot == self.windows.first?.boot { try self.backend.restore(workspace: source.workspace, snapshot: family.original.json()) }
            self.editMap { map in
                map.spaces.removeAll { family.childIDs.contains($0.id) && $0.id != source.id }
                map.families.removeAll { $0.sourceID == source.id }
                if let index = map.spaces.firstIndex(where: { $0.id == source.id }) {
                    map.spaces[index].joinedWhileFolded = manual && self.observed?.displays.count == 1 && self.observed?.displays.first?.builtin == true ? true : nil
                }
                map.layouts[source.id] = try? family.original.json()
                for id in family.childIDs where id != source.id { map.layouts.removeValue(forKey: id) }
                for key in map.cursors.keys where family.childIDs.contains(map.cursors[key] ?? "") { map.cursors[key] = source.id }
                for key in map.connectedCursors.keys where family.childIDs.contains(map.connectedCursors[key] ?? "") { map.connectedCursors[key] = source.id }
            }
        }
        if manual { try organize("Reunir grupo", work) }
        else {
            let before = try checkpoint(); editMap { $0.pending = PendingOrganization(before: before, desiredHomes: []) }; try persist()
            do { try work(); editMap { $0.pending = nil }; try persist() }
            catch { try restore(before); editMap { $0.pending = nil }; try persist(); throw error }
        }
        sync(try readDesktop())
    }
    public func eligibleSpaces(on display: Display, desktop: Desktop? = nil) -> Set<String> {
        guard let desktop = desktop ?? observed else { return [] }
        return NavigationSelection.eligible(map: map, configuration: configuration, display: display, desktop: desktop)
    }
    public var projectedSpaces: [Space] {
        guard let observed else { return map.spaces }
        return DisplayBoards(map: map, configuration: configuration, desktop: observed).spaces
    }
    public func navigationHints() -> [String: NavigationHint] {
        guard let desktop = observed else { return [:] }
        var result: [String: NavigationHint] = [:]
        for display in desktop.displays {
            guard let current = currentSpace(on: display) else { continue }
            guard let selection = try? NavigationSelection(map: map, configuration: configuration, desktop: desktop, scope: .active, displayID: display.id) else { continue }
            var neighbors: [String: String] = [:]
            for (direction, id) in selection.neighbors(on: display.id) {
                neighbors[direction.rawValue] = map.spaces.first { $0.id == id }?.name
            }
            result[display.id] = NavigationHint(name: current.name, row: current.row, column: current.column, neighbors: neighbors)
        }
        return result
    }
    public func navigate(_ direction: Direction, scope: Scope, displayID: String?) throws {
        try refresh()
        guard let desktop = observed else { throw GridError.stale }
        var selection = try NavigationSelection(map: map, configuration: configuration, desktop: desktop, scope: scope, displayID: displayID)
        guard selection.step(direction) else { throw GridError.boundary }
        try commitNavigation(selection)
    }
    // Titles and focus may change while a gesture is held. Membership, fullscreen,
    // pending recovery and display changes still require the complete reconciliation.
    private struct NavigationWindowState: Equatable {
        let identity: WindowIdentity
        let workspace: String
        let floating: Bool
        let nativeFullscreen: Bool
        let nativeMonitor: Int?
        let monitor: Int?
        init(_ window: WindowInfo) {
            identity = window.identity; workspace = window.workspace; floating = window.floating
            nativeFullscreen = window.nativeFullscreen; nativeMonitor = window.nativeMonitor; monitor = window.monitor
        }
    }
    private func canNavigateWithoutReconciliation(_ desktop: Desktop) -> Bool {
        guard map.initialized == true, map.pending == nil, let previous = observed,
              let oldWindows = previous.windows, let newWindows = desktop.windows,
              previous.topology == desktop.topology, previous.backendSession == desktop.backendSession,
              previous.nativeHomes == desktop.nativeHomes,
              previous.windowHomes == desktop.windowHomes else { return false }
        func membership(_ windows: [WindowInfo]) -> [NavigationWindowState] {
            windows.sorted { $0.id < $1.id }.map(NavigationWindowState.init)
        }
        return membership(oldWindows) == membership(newWindows)
    }
    /// Open from one fresh inventory on a stable desktop. A newly opened app or
    /// fullscreen transition needs adoption before the first organizer frame.
    public func refreshForOverview() throws {
        let desktop = try readDesktop()
        guard canNavigateWithoutReconciliation(desktop), blackoutSamples == 0,
              observed?.visible == desktop.visible, observed?.nativeVisible == desktop.nativeVisible,
              fullscreenSamples.values.allSatisfy({ $0.absent == 0 && $0.windowed == 0 }) else {
            try refresh()
            return
        }
        sync(desktop)
    }

    private func refreshForNavigation(_ selection: NavigationSelection) throws {
        let desktop = try readDesktop()
        guard canNavigateWithoutReconciliation(desktop) else { try refresh(); return }
        sync(desktop)
        try selection.validate(map: map, configuration: configuration, desktop: desktop)
        // Capture edits made since the last poll, without visiting unrelated spaces.
        let relevant = Set(selection.origin.values.map(\.spaceID) + selection.selected.values.map(\.spaceID))
        try captureVisibleLayouts(spaceIDs: relevant)
        sync(try readDesktop())
    }
    public func commitNavigation(_ selection: NavigationSelection) throws {
        guard !selection.isAtOrigin else { return }
        try refreshForNavigation(selection)
        guard let before = observed else { throw GridError.stale }
        try selection.validate(map: map, configuration: configuration, desktop: before)
        let moves = try selection.selected.keys.sorted().map { id -> (Display, Space) in
            guard let display = before.displays.first(where: { $0.id == id }),
                  let entry = selection.selected[id], let space = map.spaces.first(where: { $0.id == entry.spaceID }) else { throw GridError.stale }
            return (display, space)
        }
        for (display, space) in moves { try backend.validateTarget(workspace: space.workspace, monitor: display.monitor, window: space.nativeWindow?.id) }
        let oldCursors = map.cursors, oldAnchors = map.anchors
        do {
            for (display, space) in moves {
                guard try readDesktop().topology == before.topology else { throw GridError.stale }
                try show(space, on: display, prevalidated: true)
            }
            var actual = try readDesktop()
            guard let origin = before.displays.first(where: { $0.id == selection.originDisplayID }),
                  actual.topology == before.topology else { throw GridError.stale }
            if actual.focusedMonitor != origin.monitor {
                try backend.focus(monitor: origin.monitor, window: nil)
                actual = try readDesktop()
                if actual.focusedMonitor != origin.monitor { emit(.focusMismatch, reason: "monitor", display: origin.id) }
            }
            guard actual.topology == before.topology else { throw GridError.stale }
            for (display, space) in moves { try confirmVisible(space, on: display, desktop: actual) }
            sync(actual)
            editMap { map in
                if map.anchors == nil { map.anchors = [:] }
                for (id, entry) in selection.selected { map.anchors?[id] = entry }
            }
            try persist()
        } catch {
            let failure = error
            editMap { $0.anchors = oldAnchors }
            do { try restoreVisible(before,cursors:oldCursors) }
            catch {
                emit(.navigationRollback, reason: "failed")
                if let actual = try? readDesktop() { sync(actual) }
                throw GridError.unavailable("El cambio falló y la recuperación quedó incompleta: \(error.localizedDescription)")
            }
            emit(.navigationRollback, reason: "restored")
            sync(try readDesktop()); try persist()
            throw failure
        }
    }
    private func show(_ space: Space, on display: Display, prevalidated: Bool = false, replayLayout: Bool = true) throws {
        if !prevalidated { try backend.validateTarget(workspace: space.workspace, monitor: display.monitor, window: space.nativeWindow?.id) }
        try backend.activateTarget(workspace: space.workspace, monitor: display.monitor, window: space.nativeWindow?.id)
        var actual = try readDesktop()
        if space.nativeWindow == nil {
            // The Dock may still be settling, or rebuilding the tiling tree can raise
            // the previous app. One final activation can recover without rebuilding again.
            if replayLayout, isVisible(space, on: display, desktop: actual),
               let layout = map.layouts[space.id], let saved = try? LayoutSnapshot(json: layout),
               saved.boot == actual.windows?.first?.boot {
                try backend.restore(workspace: space.workspace, snapshot: layout)
                actual = try readDesktop()
            }
            if !isVisible(space, on: display, desktop: actual) {
                try backend.activateTarget(workspace: space.workspace, monitor: display.monitor, window: nil)
                actual = try readDesktop()
            }
        }
        try confirmVisible(space, on: display, desktop: actual)
        editMap { $0.cursors[display.id] = space.id }
    }
    private func isVisible(_ space: Space, on display: Display, desktop: Desktop) -> Bool {
        let native = desktop.nativeVisible?[display.monitor]
        if let window = space.nativeWindow { return native == window.id }
        return native == nil && desktop.visible[display.monitor] == space.workspace
    }
    private func confirmVisible(_ space: Space, on display: Display, desktop: Desktop) throws {
        guard isVisible(space, on: display, desktop: desktop) else {
            let mode = space.nativeWindow == nil ? "normal" : "fullscreen"
            emit(.navigationMismatch, reason: mode, window: space.nativeWindow, space: space.id, display: display.id)
            throw GridError.unavailable("El espacio seleccionado no quedó visible")
        }
    }
    private func restoreVisible(_ desktop: Desktop, cursors: [String: String]) throws {
        var actual = try readDesktop()
        for display in actual.displays {
            guard let old = desktop.displays.first(where: { $0.id == display.id }) else { continue }
            // A rejected native switch often changes nothing. Replaying both
            // layouts here would resize unrelated windows and steal focus.
            if desktop.nativeVisible?[old.monitor] == actual.nativeVisible?[display.monitor],
               desktop.visible[old.monitor] == actual.visible[display.monitor] { continue }
            if let id = cursors[display.id], let space = map.spaces.first(where: { $0.id == id }) {
                try show(space, on: display)
            } else if let ws = desktop.visible[old.monitor] {
                try backend.activateTarget(workspace: ws, monitor: display.monitor, window: desktop.nativeVisible?[old.monitor])
            }
            actual = try readDesktop()
        }
        if let origin = desktop.displays.first(where: { $0.monitor == desktop.focusedMonitor }),
           let survivor = actual.displays.first(where: { $0.id == origin.id }),
           survivor.monitor != actual.focusedMonitor || desktop.focusedWindow != actual.focusedWindow {
            let owner = desktop.windows?.first { $0.id == desktop.focusedWindow }?.identity
            let window = actual.windows?.first { $0.identity == owner }?.id
            try backend.focus(monitor: survivor.monitor, window: window)
        }
    }
    public func jump(gridID: String = "map", cellID: String, displayID: String?, focusing window: WindowIdentity? = nil) throws {
        try refresh()
        guard let desktop = observed, let space = map.spaces.first(where: { $0.id == cellID }) else { throw GridError.stale }
        let display = try desktop.targetDisplay(id: displayID)
        let boards = DisplayBoards(map: map, configuration: configuration, desktop: desktop)
        guard boards.contains(space.id, on: display),
              space.nativeWindow == nil || boards.eligible(on: display).contains(space.id) else {
            throw GridError.invalid("El espacio cambió de pantalla o ya no está disponible.")
        }
        if let window, !contents(of: space, desktop: desktop).contains(where: { $0.identity == window }) {
            throw GridError.invalid("La ventana cambió de espacio o ya no está disponible.")
        }
        let cursors = map.cursors
        do {
            try show(space, on: display)
            let visible = try readDesktop()
            guard visible.topology == desktop.topology else { throw GridError.stale }
            if let window, space.nativeWindow == nil {
                guard contents(of: space, desktop: visible).contains(where: { $0.identity == window }) else { throw GridError.stale }
                try focusAndObserve(window)
                guard let observed else { throw GridError.stale }
                try confirmVisible(space, on: display, desktop: observed)
            } else { sync(visible) }
            try persist()
        }
        catch {
            let restored = (try? restoreVisible(desktop, cursors: cursors)) != nil
            if let actual = try? readDesktop() { sync(actual) }
            emit(.navigationRollback, reason: restored ? "restored" : "failed")
            throw error
        }
    }
    public func selectGrid(offset: Int, displayID: String?) throws {
        guard let desktop = observed else { throw GridError.stale }
        let display = try desktop.targetDisplay(id: displayID)
        let boards = DisplayBoards(map: map, configuration: configuration, desktop: desktop)
        let allowed = boards.eligible(on: display)
        let candidates = boards.spaces.filter { allowed.contains($0.id) }.sorted { ($0.row, $0.column) < ($1.row, $1.column) }
        guard !candidates.isEmpty else { return }
        let index = candidates.firstIndex { $0.id == currentSpace(on: display)?.id } ?? 0
        let target = candidates[(index + offset % candidates.count + candidates.count) % candidates.count]
        try jump(cellID: target.id, displayID: display.id)
    }
    public func cycleWindow(offset: Int, displayID: String?) throws {
        try refresh()
        guard let desktop = observed, let display = desktop.displays.first(where: { $0.id == displayID }) ?? desktop.displays.first,
              let space = currentSpace(on: display) else { return }
        let items = contents(of: space)
        guard !items.isEmpty else { return }
        let index = items.firstIndex { $0.id == desktop.focusedWindow } ?? 0
        try focusAndObserve(items[(index + offset % items.count + items.count) % items.count].identity)
    }
    public func saveProfile(displayID: String?) throws { try captureVisibleLayouts(); try persist() }
    public func moveFocusedWindow(gridID: String, cellID: String, windowOverride: UInt32?) throws {
        guard let id = windowOverride ?? observed?.focusedWindow, let window = windows.first(where: { $0.id == id }) else { throw GridError.stale }
        try moveWindow(window.identity, to: cellID)
    }
    public func activatePinnedWindow(_ window: WindowInfo) throws {
        let desktop = try readDesktop()
        guard let live = desktop.windows?.first(where: { $0.identity == window.identity }),
              live.workspace == window.workspace, live.mode == .pinned, live.canChangeMode,
              let monitor = desktop.visible.first(where: { $0.value == live.workspace })?.key,
              desktop.nativeVisible?[monitor] == nil else { throw GridError.stale }
        try focusAndObserve(live.identity)
    }
    public func focusWindow(_ identity: WindowIdentity) throws {
        let desktop = try readDesktop()
        guard desktop.windows?.contains(where: { $0.identity == identity }) == true else { throw GridError.stale }
        try focusAndObserve(identity)
    }
    private func focusAndObserve(_ identity: WindowIdentity) throws {
        try backend.focus(window: identity.id)
        let actual = try readDesktop()
        if actual.focusedWindow != identity.id { emit(.focusMismatch, reason: "window", window: identity) }
        sync(actual)
    }
    private func checkpoint() throws -> MapCheckpoint {
        let desktop = try readDesktop()
        var layouts = map.layouts
        let normal = map.spaces.filter { $0.nativeWindow == nil }
        let workspaces = Set(normal.map(\.workspace))
        let occupied = Set((desktop.windows ?? []).map(\.workspace))
        let reserved = Set((desktop.windowHomes ?? []).map(\.workspace))
        let live = Set((desktop.windows ?? []).map(\.identity))
        for space in normal {
            if occupied.contains(space.workspace) {
                layouts[space.id] = try backend.snapshot(workspace: space.workspace)
            } else if !reserved.contains(space.workspace) {
                // A vacated workspace must not retain the departing windows in its undo image.
                layouts[space.id] = try LayoutSnapshot(boot: desktop.windows?.first?.boot ?? "", tree: .root([])).json()
            }
        }
        return MapCheckpoint(spaces: map.spaces, families: map.families, fullscreens: map.fullscreens,
                             homes: desktop.windowHomes?.filter { home in
                                 workspaces.contains(home.workspace) && live.contains(WindowIdentity(id: home.id, pid: home.pid, boot: home.boot))
                             } ?? [], layouts: layouts, placeTemplates: map.placeTemplates)
    }
    private func restore(_ checkpoint: MapCheckpoint, restoreWindows: Bool = true) throws {
        var next = map
        next.spaces = checkpoint.spaces; next.families = checkpoint.families; next.fullscreens = checkpoint.fullscreens
        next.placeTemplates = checkpoint.placeTemplates
        let ids = Set(checkpoint.spaces.map(\.id))
        next.cursors = next.cursors.filter { ids.contains($0.value) }
        next.connectedCursors = next.connectedCursors.filter { ids.contains($0.value) }
        next.anchors = next.anchors?.filter { ids.contains($0.value.spaceID) }
        next.layouts = restoreWindows ? checkpoint.layouts : next.layouts.filter { ids.contains($0.key) }
        let repaired = next.repairAdaptedGeometry()
        try next.validate()
        if !repaired.isEmpty { try backupBeforeAdaptedRepair() }
        let actual = try readDesktop()
        let live = Set((actual.windows ?? []).map(\.identity))
        let homes = checkpoint.homes.filter { live.contains(WindowIdentity(id: $0.id, pid: $0.pid, boot: $0.boot)) }
        if restoreWindows { try backend.recoverWindowHomes(homes) }
        for space in checkpoint.spaces where restoreWindows && space.nativeWindow == nil {
            if let json = checkpoint.layouts[space.id], let saved = try? LayoutSnapshot(json: json), saved.boot == actual.windows?.first?.boot {
                try backend.restore(workspace: space.workspace, snapshot: json)
            }
        }
        state.dynamicMap = next
        if !repaired.isEmpty { recoveryNotice = "Se repararon las posiciones adaptadas al recuperar la organización anterior." }
        sync(try readDesktop())
    }
    private func organize(_ label: String, recordsUserPlacement: Bool = true, moving: WindowIdentity? = nil,
                          validate: () throws -> Void = {}, _ work: () throws -> Void) throws {
        try refresh()
        guard let desktop = observed, blackoutSamples == 0, map.pending == nil else { throw GridError.stale }
        try validate()
        let before = try checkpoint()
        let originalMap = map
        let previousWorkspaces = Dictionary(uniqueKeysWithValues: windows.map { ($0.identity, $0.workspace) })
        defer { rememberPlaceWorkspaces(windows) }
        var switched = false
        editMap { $0.pending = PendingOrganization(before: before, desiredHomes: []) }
        do { try persist() } catch { state.dynamicMap = originalMap; throw error }
        do {
            try work()
            let actual = try readDesktop()
            guard actual.topology == desktop.topology else { throw GridError.stale }
            sync(actual)
            if let moving {
                try retireVacatedSpace(moving, before: desktop, after: actual, switched: &switched)
            }
            let after = try checkpoint()
            editMap { map in
                map.pending = nil; map.layouts = after.layouts
                map.undo.append(OrganizationUndo(label: label, before: before, after: after, topology: desktop.topology))
                if map.undo.count > 20 { map.undo.removeFirst(map.undo.count - 20) }
            }
            if recordsUserPlacement {
                recordUserPlaced(windows.filter { window in
                    previousWorkspaces[window.identity].map { $0 != window.workspace } ?? false
                }.map(\.identity))
                rebuildPlaceTemplates(before: before, after: after)
            }
            try persist()
        } catch {
            state.dynamicMap = originalMap
            editMap { $0.pending = PendingOrganization(before: before, desiredHomes: []) }
            try restore(before)
            if switched {
                try restoreVisible(desktop, cursors: originalMap.cursors)
                sync(try readDesktop())
            }
            editMap { $0.pending = nil }
            try persist(); throw error
        }
    }
    private func rebuildPlaceTemplates(before: MapCheckpoint, after: MapCheckpoint) {
        guard !windows.isEmpty else { return }
        let previousSpaces = Dictionary(uniqueKeysWithValues: before.spaces.map { ($0.id, $0) })
        for space in after.spaces {
            let previous = before.layouts[space.id].flatMap { try? LayoutSnapshot(json: $0) }
            let current = after.layouts[space.id].flatMap { try? LayoutSnapshot(json: $0) }
            // Card labels and geometry do not invalidate slots for temporarily closed apps.
            let changed = previousSpaces[space.id]?.nativeWindow != space.nativeWindow || previous?.boot != current?.boot || previous?.tree != current?.tree
                || !floatingGeometryMatches(previous?.floating ?? [], current?.floating ?? [])
            if changed { capturePlaceTemplate(space, layout: current, preservingContractions: false) }
        }
        let ids = Set(after.spaces.map(\.id))
        editMap { $0.placeTemplates = $0.placeTemplates.map { $0.filter { ids.contains($0.key) } } }
    }
    public func undo() throws {
        try refresh()
        defer { rememberPlaceWorkspaces(windows) }
        guard let action = map.undo.last else { return }
        guard let desktop = observed, desktop.topology == action.topology, blackoutSamples == 0, map.pending == nil else {
            throw GridError.stale
        }
        let current = try checkpoint()
        let actual = try readDesktop()
        let restoreWindows = try action.validateUndo(current: current, desktop: actual)
        let removed = action.removedWorkspaces
        let retiring = actual.displays.compactMap { display -> (Display, Space)? in
            guard let workspace = actual.visible[display.monitor], removed.contains(workspace),
                  let space = map.spaces.first(where: { $0.workspace == workspace && $0.nativeWindow == nil }) else { return nil }
            return (display, space)
        }
        let original = map
        if restoreWindows {
            editMap { $0.pending = PendingOrganization(before: current, desiredHomes: []) }
            do { try persist() } catch { state.dynamicMap = original; throw error }
        }
        var switched = false
        do {
            try restore(action.before, restoreWindows: restoreWindows)
            for (display, space) in retiring {
                guard let desktop = observed, desktop.topology == action.topology else { throw GridError.stale }
                guard desktop.visible[display.monitor] == space.workspace else { continue }
                let moved = action.after.homes.first { $0.workspace == space.workspace }
                let preferred = action.before.homes.first { $0.id == moved?.id && $0.pid == moved?.pid && $0.boot == moved?.boot }
                guard isVisible(space, on: display, desktop: desktop),
                      let target = replacementSpace(for: space, on: display, preferred: preferred?.workspace, desktop: desktop, allowEmpty: true) else {
                    throw GridError.invalid("Abrí otro espacio en esta pantalla antes de deshacer.")
                }
                switched = true
                try show(target, on: display, replayLayout: false)
                sync(try readDesktop())
            }
            guard observed?.topology == action.topology else { throw GridError.stale }
            if action.label != "Aplicar setup" { rebuildPlaceTemplates(before: current, after: try checkpoint()) }
            editMap { $0.pending = nil; $0.undo.removeLast() }
            try persist()
        } catch {
            // Keep the same undo entry until the entire restoration and save succeed.
            state.dynamicMap = original
            if restoreWindows {
                editMap { $0.pending = PendingOrganization(before: current, desiredHomes: []) }
                try restore(current)
            }
            if switched { try restoreVisible(actual, cursors: original.cursors) }
            sync(try readDesktop())
            editMap { $0.pending = nil }
            try persist()
            throw error
        }
    }
    public func createSpace(nearID: String?, displayID: String?, row: Int? = nil, column: Int? = nil, moving: WindowIdentity? = nil) throws -> String {
        let id = UUID().uuidString
        var destinationID = id
        try organize("Crear espacio", moving: moving) {
            guard let desktop = self.observed else { throw GridError.stale }
            let display = try desktop.targetDisplay(id: displayID)
            let board = self.role(display)
            let combined = desktop.displays.count == 1
            let boards = DisplayBoards(map: self.map, configuration: self.configuration, desktop: desktop)
            let geometry = boards.spaces(on: display)
            let current = self.currentSpace(on: display)
            let anchor = geometry.first { $0.id == nearID } ?? geometry.first { $0.id == current?.id }
                ?? geometry.first ?? self.map.spaces.last!
            let reserved = boards.reservedRects(on: display)
            let neighbor = BoardOutline(spaces: geometry, reserved: reserved).nearestVacancy(to: anchor.rect)
            let requested = SpaceRect(row: row ?? neighbor?.row ?? 0, column: column ?? neighbor?.column ?? 0)
            guard requested.isValid, !geometry.contains(where: { $0.rect.overlaps(requested) }) else {
                throw GridError.invalid("La posición ya está ocupada")
            }
            let targetAnchor = self.map.spaces.first { $0.board == board && !$0.isDormant }
                ?? self.map.spaces.first { $0.board == board } ?? anchor
            let canonical = self.map.frontier(near:targetAnchor)
            let position = combined ? canonical : requested
            guard self.map.fits(position,board:board) else { throw GridError.invalid("La posición ya está ocupada") }
            var space = Space(id:id,name:"Nuevo espacio",row:position.row,column:position.column,
                workspace:"grid-space-\(id.replacingOccurrences(of:"-",with:""))",preferredRole:board)
            space.userCreated = true; space.dormant = false; space.boardID = board
            if combined { space.foldedRect = requested }
            else if desktop.displays.filter({ self.role($0) == board }).count > 1 {
                space.preferredDisplay = display.id
            }
            let incoming = moving.flatMap { identity in self.windows.first { $0.identity == identity } }
            if incoming?.nativeFullscreen == false { space.createdForWindow = true }
            self.editMap { $0.spaces.append(space) }
            if let moving {
                guard let window = incoming else { throw GridError.invalid("Esta ventana ya no está disponible para mover") }
                if window.nativeFullscreen {
                    destinationID = try self.relocateFullscreen(window, to: space)
                    return
                }
                let sourceID = self.map.spaces.first { $0.workspace == window.workspace && $0.nativeWindow == nil }?.id
                try self.backend.moveVerified(window: moving, workspace: space.workspace)
                if let sourceID { self.markEdited(sourceID) }
            }
        }
        return destinationID
    }
    public func keepSpace(_ id: String) throws {
        try organize("Conservar espacio") {
            guard let index = self.map.spaces.firstIndex(where: { $0.id == id && $0.createdForWindow == true }) else { throw GridError.stale }
            self.editMap { $0.spaces[index].createdForWindow = nil }
        }
    }
    // Run only inside an explicit move, never from polling, relaunch or fullscreen reconciliation.
    private func retireVacatedSpace(_ identity: WindowIdentity, before: Desktop, after: Desktop, switched: inout Bool) throws {
        guard let old = before.windows?.first(where: { $0.identity == identity && !$0.nativeFullscreen }),
              let moved = after.windows?.first(where: { $0.identity == identity && !$0.nativeFullscreen }),
              old.workspace != moved.workspace,
              let source = map.spaces.first(where: { $0.workspace == old.workspace && $0.nativeWindow == nil }),
              source.createdForWindow == true, source.sourceID == nil, !source.isDormant,
              !map.families.contains(where: { $0.sourceID == source.id || $0.childIDs.contains(source.id) }),
              !map.fullscreens.contains(where: { $0.homeID == source.id || $0.spaceID == source.id }),
              !map.spaces.contains(where: { $0.workspace == source.workspace && $0.id != source.id }),
              before.windows?.filter({ $0.workspace == source.workspace }).count == 1,
              before.windowHomes?.contains(where: { $0.workspace == source.workspace && WindowIdentity(id: $0.id, pid: $0.pid, boot: $0.boot) != identity }) == false,
              after.windows?.contains(where: { $0.workspace == source.workspace }) == false,
              after.windowHomes?.contains(where: { $0.workspace == source.workspace }) == false,
              let target = map.spaces.first(where: { $0.workspace == moved.workspace && $0.nativeWindow == nil }) else { return }
        if let template = map.placeTemplates?[source.id] {
            guard template.slots.count <= 1, template.slots.allSatisfy({ $0.bundleID == old.bundleID }) else { return }
        }
        let display = after.displays.first { after.visible[$0.monitor] == source.workspace }
        var latest = after
        if let display {
            guard isVisible(source, on: display, desktop: after),
                  let replacement = replacementSpace(for: source, on: display, preferred: target.workspace, desktop: after) else { return }
            try backend.validateTarget(workspace: replacement.workspace, monitor: display.monitor, window: nil)
            switched = true
            // The drop just changed this layout. Do not replay a pre-drop snapshot here.
            try backend.activateTarget(workspace: replacement.workspace, monitor: display.monitor, window: nil)
            if after.focusedMonitor != display.monitor { try backend.focus(monitor: after.focusedMonitor, window: nil) }
            latest = try readDesktop()
            try confirmVisible(replacement, on: display, desktop: latest)
        } else {
            latest = try readDesktop()
        }
        guard latest.topology == before.topology else { throw GridError.stale }
        sync(latest)
        guard !latest.visible.values.contains(source.workspace),
              latest.windows?.contains(where: { $0.identity == identity && $0.workspace == target.workspace && !$0.nativeFullscreen }) == true,
              latest.windows?.contains(where: { $0.workspace == source.workspace }) == false,
              latest.windowHomes?.contains(where: { $0.workspace == source.workspace }) == false else { return }
        editMap { map in
            map.spaces.removeAll { $0.id == source.id }
            Self.clearReferences(to: source.id, in: &map)
        }
    }
    private func replacementSpace(for source: Space, on display: Display, preferred: String?, desktop: Desktop, allowEmpty: Bool = false) -> Space? {
        let allowed = eligibleSpaces(on: display, desktop: desktop)
        let candidates = map.spaces.filter {
            $0.id != source.id && $0.nativeWindow == nil && allowed.contains($0.id) && (allowEmpty || !contents(of: $0, desktop: desktop).isEmpty)
        }
        if let target = candidates.first(where: { $0.workspace == preferred }) { return target }
        func distance(_ space: Space) -> Int { abs(space.row - source.row) + abs(space.column - source.column) }
        return candidates.min { distance($0) < distance($1) }
    }
    private static func clearReferences(to id: String, in map: inout SpaceMap) {
        map.layouts.removeValue(forKey: id)
        map.placeTemplates?.removeValue(forKey: id)
        // Keep the deleted map stable across the next refresh's place pruning.
        map.fullscreenPlaces?.removeAll { place in !map.spaces.contains { $0.workspace == place.space.workspace } }
        map.cursors = map.cursors.filter { $0.value != id }
        map.connectedCursors = map.connectedCursors.filter { $0.value != id }
        map.anchors = map.anchors?.filter { $0.value.spaceID != id }
    }
    public func removeEmptySpace(_ id:String) throws {
        let originalDesktop = observed, originalCursors = map.cursors
        var switched = false
        do {
            var hiddenHome = false
            try organize("Eliminar espacio vacío", validate: { _ = try self.emptySpaceForRemoval(id) }) {
                let space = try self.emptySpaceForRemoval(id)
                guard let desktop = self.observed else { throw GridError.stale }
                hiddenHome = self.map.fullscreens.contains { $0.homeID == id }
                // Leave a visible empty workspace first, otherwise discovery recreates it on the next poll.
                for display in desktop.displays where self.currentSpace(on:display)?.id == id {
                    let allowed = self.eligibleSpaces(on:display).subtracting([id])
                    guard let target = self.map.spaces.filter({ allowed.contains($0.id) }).min(by: {
                        abs($0.row-space.row)+abs($0.column-space.column) < abs($1.row-space.row)+abs($1.column-space.column)
                    }) else { throw GridError.invalid("Creá o elegí otro espacio en esta pantalla antes de eliminar el actual") }
                    switched = true; try self.show(target,on:display)
                }
                self.editMap { map in
                    for index in map.families.indices.reversed() {
                        var family = map.families[index]
                        guard family.childIDs.contains(id) || family.sourceID == id else { continue }
                        family.childIDs.removeAll { $0 == id }
                        if family.childIDs.count < 2 {
                            for child in map.spaces.indices where family.childIDs.contains(map.spaces[child].id) { map.spaces[child].sourceID = nil }
                            map.families.remove(at:index)
                        } else {
                            if family.sourceID == id { family.sourceID = family.childIDs[0] }
                            family.manuallyEdited = true
                            for child in map.spaces.indices where family.childIDs.contains(map.spaces[child].id) {
                                map.spaces[child].sourceID = map.spaces[child].id == family.sourceID ? nil : family.sourceID
                            }
                            map.families[index] = family
                        }
                    }
                    if hiddenHome, let index = map.spaces.firstIndex(where: { $0.id == id }) {
                        // Keep the routing identity for fullscreen exit, but free the grid slot.
                        map.spaces[index].hiddenFullscreenHome = true
                        map.spaces[index].dormant = true
                        map.spaces[index].userCreated = false
                        map.spaces[index].sourceID = nil
                    } else {
                        map.spaces.removeAll { $0.id == id }
                    }
                    Self.clearReferences(to: id, in: &map)
                }
            }
            if hiddenHome { emit(.fullscreenHomeHidden, space: id) }
        } catch {
            let failure = error
            if switched, let originalDesktop { try restoreVisible(originalDesktop,cursors:originalCursors) }
            throw failure
        }
    }
    private func emptySpaceForRemoval(_ id: String) throws -> Space {
        guard let space = map.spaces.first(where: { $0.id == id }), space.hiddenFullscreenHome != true else {
            throw GridError.invalid("El espacio ya no existe")
        }
        let fullscreenOwners = Set(map.fullscreens.filter { $0.homeID == id }.map(\.identity))
        let desktop = try readDesktop()
        guard desktop.windows != nil else { throw GridError.unavailable("AeroGrid todavía está verificando las ventanas de este espacio") }
        guard space.nativeWindow == nil, contents(of: space, desktop: desktop).isEmpty else {
            throw GridError.invalid("Mové o cerrá sus ventanas antes de eliminar el espacio")
        }
        guard desktop.windowHomes?.contains(where: { home in
            home.workspace == space.workspace
                && !fullscreenOwners.contains(WindowIdentity(id: home.id, pid: home.pid, boot: home.boot))
        }) != true else {
            throw GridError.unavailable("AeroGrid todavía está verificando las ventanas de este espacio")
        }
        guard map.spaces.count > 1 else {
            throw GridError.invalid("Creá otro espacio antes de eliminar éste")
        }
        return space
    }
    public func revealEmptySpace(_ id: String) throws {
        try organize("Crear espacio") {
            guard let index = self.map.spaces.firstIndex(where: { $0.id == id }),
                  self.map.spaces[index].nativeWindow == nil else { throw GridError.stale }
            let space = self.map.spaces[index]
            guard self.map.fits(space.rect, board: space.board, excluding: [space.id]) else { throw GridError.invalid("Este lugar ya está ocupado") }
            self.editMap { map in
                map.spaces[index].userCreated = true
                map.spaces[index].createdForWindow = nil
                map.spaces[index].dormant = false
                map.spaces[index].hiddenFullscreenHome = nil
            }
        }
    }
    public func renameSpace(_ id: String, name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 120 else { throw GridError.invalid("Escribí un nombre de hasta 120 caracteres") }
        try organize("Renombrar espacio") {
            guard let index = self.map.spaces.firstIndex(where: { $0.id == id }) else { throw GridError.stale }
            self.editMap { map in
                map.spaces[index].name = name
                map.spaces[index].automaticName = false
                map.spaces[index].createdForWindow = nil
                map.spaces[index].userCreated = true
            }
            self.markEdited(id)
        }
    }
    public func useAutomaticName(_ id: String) throws {
        try organize("Usar nombre automático") {
            guard let index = self.map.spaces.firstIndex(where: { $0.id == id }) else { throw GridError.stale }
            self.editMap { $0.spaces[index].automaticName = true }
        }
    }
    /// Only a deliberate edit commits a visiting fullscreen to its displayed slot.
    /// The organization checkpoint already contains the original board for Undo.
    private func prepareFullscreenEdit(_ id: String, beside otherID: String? = nil) throws {
        guard let desktop = observed, desktop.displays.count > 1,
              let index = map.spaces.firstIndex(where: { $0.id == id }),
              let identity = map.spaces[index].nativeWindow else { return }
        let boards = DisplayBoards(map: map, configuration: configuration, desktop: desktop)
        guard let monitor = windows.first(where: { $0.identity == identity && $0.nativeFullscreen })?.nativeMonitor,
              let display = desktop.displays.first(where: { $0.monitor == monitor }),
              let projected = boards.spaces(on: display).first(where: { $0.id == id }) else {
            throw GridError.invalid("El fullscreen pertenece a otra pantalla física")
        }
        let board = role(display)
        if let otherID, !boards.contains(otherID, on: display) {
            // Legacy move commands can address an unused import slot by ID.
            guard let slot = map.spaces.first(where: { $0.id == otherID && $0.isDormant }),
                  slot.board == board, slot.preferredDisplay == nil || slot.preferredDisplay == display.id else {
                throw GridError.invalid("El fullscreen pertenece a otra pantalla física")
            }
        }
        guard projected.board != board || (projected.preferredDisplay != nil && projected.preferredDisplay != display.id) else { return }
        editMap { map in
            map.spaces[index].rect = projected.rect
            map.spaces[index].boardID = board
            map.spaces[index].preferredRole = board
            map.spaces[index].preferredDisplay = display.id
            map.spaces[index].foldedRect = nil
        }
    }

    public func moveSpace(_ id: String, to targetID: String) throws {
        guard id != targetID else { return }
        try organize("Intercambiar espacios") {
            try self.prepareFullscreenEdit(id, beside: targetID)
            try self.prepareFullscreenEdit(targetID, beside: id)
            guard let i = self.map.spaces.firstIndex(where: { $0.id == id }),
                  let j = self.map.spaces.firstIndex(where: { $0.id == targetID }) else { throw GridError.stale }
            let origin = self.map.spaces[i], target = self.map.spaces[j]
            if (self.observed?.displays.count ?? 0) > 1 && origin.preferredRole != target.preferredRole && (origin.nativeWindow != nil || target.nativeWindow != nil) {
                throw GridError.invalid("El fullscreen no se puede intercambiar con otra pantalla")
            }
            if self.observed?.displays.count == 1 {
                let projected = self.map.projectedSpaces(combined: true)
                guard let a = projected.first(where: { $0.id == id }), let b = projected.first(where: { $0.id == targetID }) else { throw GridError.stale }
                var aRect = a.rect, bRect = b.rect
                aRect.row = b.row; aRect.column = b.column; bRect.row = a.row; bRect.column = a.column
                let others = projected.filter { $0.id != id && $0.id != targetID && !$0.isDormant }
                guard !aRect.overlaps(bRect), !others.contains(where: { $0.rect.overlaps(aRect) || $0.rect.overlaps(bRect) }) else { throw GridError.invalid("Los tamaños no permiten ese intercambio") }
                self.editMap { $0.spaces[i].foldedRect = aRect; $0.spaces[j].foldedRect = bRect }
                self.markEdited(id); self.markEdited(targetID); return
            }
            var next = self.map
            next.spaces[i].row = target.row; next.spaces[i].column = target.column
            next.spaces[j].row = origin.row; next.spaces[j].column = origin.column
            next.spaces[i].foldedRect = nil; next.spaces[j].foldedRect = nil
            next.spaces[i].boardID = target.board; next.spaces[i].preferredRole = target.preferredRole; next.spaces[i].preferredDisplay = target.preferredDisplay
            next.spaces[j].boardID = origin.board; next.spaces[j].preferredRole = origin.preferredRole; next.spaces[j].preferredDisplay = origin.preferredDisplay
            try next.validate()
            self.state.dynamicMap = next; self.markEdited(id); self.markEdited(targetID)
        }
    }
    public func insertSpace(_ id: String, beside targetID: String, edge: Direction) throws {
        guard id != targetID else { return }
        try organize("Reordenar espacios") {
            try self.prepareFullscreenEdit(id, beside: targetID)
            try self.prepareFullscreenEdit(targetID)
            guard let source = self.map.spaces.first(where: { $0.id == id }),
                  let target = self.map.spaces.first(where: { $0.id == targetID }), !target.isDormant else { throw GridError.stale }
            let combined = self.observed?.displays.count == 1
            var members = self.map.projectedSpaces(combined:combined).filter { combined || $0.board == target.board }
            if !members.contains(where: { $0.id == id }) { members.append(source) }
            let plan = try SpaceInsertion.plan(spaces:members,sourceID:id,targetID:targetID,edge:edge,closesSourceGap:combined || source.board == target.board)
            let changed = members.filter { plan[$0.id] != $0.rect }.map(\.id)
            var next = self.map
            for index in next.spaces.indices {
                let memberID = next.spaces[index].id
                guard let rect = plan[memberID] else { continue }
                if combined {
                    // Freeze the projection for unaffected members, too: a mixed-board
                    // edit must not make its unedited neighbors jump on the next refresh.
                    next.spaces[index].foldedRect = rect
                } else {
                    next.spaces[index].rect = rect; next.spaces[index].foldedRect = nil
                    if memberID == id {
                        next.spaces[index].boardID = target.board
                        next.spaces[index].preferredRole = target.preferredRole
                        next.spaces[index].preferredDisplay = target.preferredDisplay
                    }
                }
            }
            if let index = next.spaces.firstIndex(where: { $0.id == id }) {
                next.spaces[index].dormant = false; next.spaces[index].userCreated = true
            }
            try next.validate(); self.state.dynamicMap = next
            for memberID in Set(changed + [id]) { self.markEdited(memberID) }
        }
    }
    public func moveSpace(_ id: String, row: Int, column: Int) throws {
        guard let source = map.spaces.first(where: { $0.id == id }) else { throw GridError.stale }
        if let target = map.spaces.first(where: { $0.id != id && !$0.isDormant && $0.board == source.board && $0.rect.contains(row: row, column: column) }) {
            try moveSpace(id, to: target.id); return
        }
        try setSpaceRect(id, rect: SpaceRect(row: row, column: column, width: source.rect.width, height: source.rect.height))
    }
    public func setSpaceRect(_ id: String, rect: SpaceRect, displayID: String? = nil) throws {
        try organize("Cambiar posición o tamaño") {
            try self.prepareFullscreenEdit(id)
            guard let index = self.map.spaces.firstIndex(where: { $0.id == id }) else { throw GridError.stale }
            var source = self.map.spaces[index]
            if let displayID, self.observed?.displays.count != 1 {
                guard let display = self.observed?.displays.first(where: { $0.id == displayID }) else { throw GridError.stale }
                if let native = source.nativeWindow, self.windows.first(where: { $0.identity == native })?.nativeMonitor != display.monitor { throw GridError.invalid("El fullscreen pertenece a otra pantalla") }
                source.preferredRole = self.role(display); source.boardID = source.preferredRole; source.preferredDisplay = displayID
            }
            if self.observed?.displays.count == 1 {
                guard (1...64).contains(rect.width), (1...64).contains(rect.height), abs(rect.row) <= 100000, abs(rect.column) <= 100000,
                      !self.map.projectedSpaces(combined: true).contains(where: { $0.id != id && !$0.isDormant && $0.rect.overlaps(rect) }) else { throw GridError.invalid("El casillero completo no cabe") }
                self.editMap { $0.spaces[index].foldedRect = rect; $0.spaces[index].userCreated = true }
                self.markEdited(id); return
            }
            guard self.map.fits(rect, board: source.board, excluding: [id]) else { throw GridError.invalid("El casillero completo no cabe; no se moverán los demás") }
            self.editMap { $0.spaces[index] = source; $0.spaces[index].foldedRect = nil; $0.spaces[index].rect = rect; $0.spaces[index].dormant = false; $0.spaces[index].userCreated = true }
            self.markEdited(id)
        }
    }
    public func assignSpace(_ id: String, displayID: String) throws {
        try organize("Asignar pantalla") {
            guard let display = self.observed?.displays.first(where: { $0.id == displayID }),
                  let index = self.map.spaces.firstIndex(where: { $0.id == id }) else { throw GridError.stale }
            var source = self.map.spaces[index]
            if let native = source.nativeWindow, self.windows.first(where: { $0.identity == native })?.nativeMonitor != display.monitor {
                throw GridError.invalid("El fullscreen pertenece a otra pantalla física")
            }
            source.foldedRect = nil
            source.preferredRole = self.role(display); source.boardID = source.preferredRole; source.preferredDisplay = display.id
            if !self.map.fits(source.rect, board: source.board, excluding: [id]) { source.rect = self.map.frontier(near: source, width: source.rect.width, height: source.rect.height) }
            source.dormant = false; source.userCreated = true
            self.editMap { $0.spaces[index] = source }; self.markEdited(id)
        }
    }
    public func moveWindow(_ identity: WindowIdentity, to destinationID: String, layout: String? = nil, orientation: String? = nil) throws {
        if layout != nil || orientation != nil {
            guard let layout, let orientation, ["tiles", "accordion"].contains(layout), ["h", "v"].contains(orientation) else { throw GridError.invalid("Invalid drop arrangement") }
        }
        try organize("Mover ventana", moving: identity) {
            guard let live = self.windows.first(where: { $0.identity == identity }), let target = self.map.spaces.first(where: { $0.id == destinationID }) else { throw GridError.stale }
            self.recordUserPlaced([identity])
            if live.nativeFullscreen {
                guard layout == nil else { throw GridError.invalid("Elegí un espacio vacío para mover una app en fullscreen") }
                _ = try self.relocateFullscreen(live, to: target)
                return
            }
            guard target.nativeWindow == nil else { throw GridError.invalid("Elegí un espacio sin fullscreen para reagrupar esta ventana") }
            let source = self.map.spaces.first { $0.workspace == live.workspace && $0.nativeWindow == nil }
            try self.backend.moveVerified(window: identity, workspace: target.workspace)
            if let layout, let orientation {
                var saved = try self.snapshot(target); saved.tree.layout = layout; saved.tree.orientation = orientation
                try self.backend.restore(workspace: target.workspace, snapshot: saved.json())
            }
            if let source { self.markEdited(source.id) }
            self.markEdited(target.id)
        }
    }
    private func relocateFullscreen(_ window: WindowInfo, to target: Space) throws -> String {
        guard let sourceIndex = map.spaces.firstIndex(where: { $0.nativeWindow == window.identity }),
              let targetIndex = map.spaces.firstIndex(where: { $0.id == target.id }) else { throw GridError.stale }
        if sourceIndex == targetIndex { return target.id }
        try prepareFullscreenEdit(map.spaces[sourceIndex].id, beside: target.id)
        let source = map.spaces[sourceIndex]
        let fullscreenOwners = Set(windows.filter(\.nativeFullscreen).map(\.identity))
        let hasPendingWindows = observed?.windowHomes?.contains { home in
            home.workspace == target.workspace && !fullscreenOwners.contains(WindowIdentity(id: home.id, pid: home.pid, boot: home.boot))
        } ?? false
        guard target.nativeWindow == nil, contents(of: target).isEmpty, !hasPendingWindows else {
            throw GridError.invalid("Elegí un espacio vacío o un + para mover una app en fullscreen")
        }
        let combined = observed?.displays.count == 1
        guard let monitor = window.nativeMonitor, observed?.displays.contains(where: { $0.monitor == monitor }) == true else {
            throw GridError.invalid("El fullscreen pertenece a otra pantalla física")
        }
        var next = map
        // Move map rectangles only: the window keeps its exact native Space and home.
        if combined {
            let projected = map.projectedSpaces(combined: true)
            guard let origin = projected.first(where: { $0.id == source.id }),
                  let destination = projected.first(where: { $0.id == target.id }) else { throw GridError.stale }
            next.spaces[sourceIndex].foldedRect = destination.rect
            next.spaces[targetIndex].foldedRect = origin.rect
        } else {
            next.spaces[sourceIndex].rect = target.rect
            next.spaces[targetIndex].rect = source.rect
            next.spaces[sourceIndex].foldedRect = nil; next.spaces[targetIndex].foldedRect = nil
            next.spaces[sourceIndex].boardID = target.board
            next.spaces[sourceIndex].preferredRole = target.preferredRole; next.spaces[sourceIndex].preferredDisplay = target.preferredDisplay
            next.spaces[targetIndex].boardID = source.board
            next.spaces[targetIndex].preferredRole = source.preferredRole; next.spaces[targetIndex].preferredDisplay = source.preferredDisplay
        }
        next.spaces[sourceIndex].dormant = false; next.spaces[sourceIndex].userCreated = true
        next.spaces[targetIndex].dormant = false; next.spaces[targetIndex].userCreated = true
        next.spaces[targetIndex].createdForWindow = nil
        try next.validate(); state.dynamicMap = next
        markEdited(source.id); markEdited(target.id)
        recordUserPlaced([window.identity])
        return source.id
    }
    public func setWindowMode(_ mode: WindowMode, for expected: WindowInfo, requireFocus: Bool = false) throws {
        guard expected.mode != mode else { return }
        func validWindow() throws -> WindowInfo {
            guard let window = windows.first(where: { $0.identity == expected.identity }),
                  window.workspace == expected.workspace, window.canChangeMode, window.mode == expected.mode,
                  !requireFocus || observed?.focusedWindow == window.id else {
                throw GridError.invalid("La ventana cambió. Volvé a elegirla en el mapa.")
            }
            return window
        }
        try organize(mode.title, validate: { _ = try validWindow() }) {
            let live = try validWindow()
            guard let space = map.spaces.first(where: { $0.workspace == live.workspace && $0.nativeWindow == nil }),
                  let desktop = observed,
                  let display = desktop.displays.first(where: { $0.monitor == live.monitor || desktop.visible[$0.monitor] == live.workspace })
                      ?? desktop.displays.first(where: { $0.id == space.preferredDisplay }) ?? desktop.displays.first else { throw GridError.stale }
            var layout = try snapshot(space).changingMode(of: live, to: mode, in: space, display: display, history: map.undo)
            if mode == .floating, desktop.visible[display.monitor] == live.workspace, desktop.nativeVisible?[display.monitor] == nil {
                layout.focus = live.id
            }
            try backend.restore(workspace: live.workspace, snapshot: layout.json())
            guard let changed = try readDesktop().windows?.first(where: { $0.identity == live.identity }),
                  changed.canChangeMode, changed.workspace == live.workspace, changed.mode == mode else {
                throw GridError.unavailable("No se pudo aplicar el cambio a esta ventana.")
            }
            markEdited(space.id)
            recordUserPlaced([live.identity])
        }
    }
    public func placeWindow(_ identity: WindowIdentity, in destinationID: String, group: Set<UInt32>, placement: WindowPlacement, expectedTarget: LayoutNode? = nil, expectedSourceWorkspace: String? = nil) throws {
        try organize("Distribuir ventana", moving: identity) {
            guard let live = self.windows.first(where: { $0.identity == identity }) else { throw GridError.invalid("La ventana ya no está disponible con el mismo dueño") }
            guard !live.nativeFullscreen, !live.floating else { throw GridError.invalid("Esta ventana es flotante o fullscreen; movela como ventana completa") }
            guard let target = self.map.spaces.first(where: { $0.id == destinationID }), target.nativeWindow == nil else { throw GridError.invalid("El espacio de destino ya no está disponible") }
            guard expectedSourceWorkspace == nil || live.workspace == expectedSourceWorkspace else { throw GridError.invalid("La ventana cambió de espacio durante la edición") }
            let source = self.map.spaces.first { $0.workspace == live.workspace && $0.nativeWindow == nil }
            let sourceLayout = try source.map(self.snapshot)
            func find(_ node: LayoutNode) -> LayoutNode? {
                if node.id == identity.id && node.pid == identity.pid { return node }
                return (node.children ?? []).compactMap(find).first
            }
            guard let incoming = sourceLayout.flatMap({ find($0.tree) }) else { throw GridError.invalid("La ventana ya no figura en el grupo de origen") }
            let saved = try self.snapshot(target)
            guard saved.boot == identity.boot else { throw GridError.invalid("El backend reinició durante la distribución") }
            guard expectedTarget == nil || saved.tree == expectedTarget else { throw GridError.invalid("La distribución cambió desde la vista previa; elegí de nuevo") }
            let result = try saved.placing(incoming, beside: group, placement: placement)
            if live.workspace != target.workspace { try self.backend.moveVerified(window: identity, workspace: target.workspace) }
            try self.backend.restore(workspace: target.workspace, snapshot: result.json())
            self.recordUserPlaced([identity])
            if let source { self.markEdited(source.id) }
            self.markEdited(target.id)
        }
    }
    public func makeMergePreview(_ sourceID: String, into targetID: String) throws -> MergePreview {
        try refresh()
        guard let source = map.spaces.first(where: { $0.id == sourceID }), let target = map.spaces.first(where: { $0.id == targetID }),
              source.id != target.id, source.nativeWindow == nil, target.nativeWindow == nil else { throw GridError.invalid("Seleccioná dos espacios normales diferentes") }
        let moving = contents(of: source), existing = contents(of: target)
        guard !moving.isEmpty else { throw GridError.invalid("El espacio de origen está vacío") }
        let sourceLayout = try snapshot(source), targetLayout = try snapshot(target)
        let result = try targetLayout.merging(sourceLayout, sourceOwners: Set(moving.map(\.identity)),
            targetOwners: Set(windows.filter { $0.workspace == target.workspace }.map(\.identity)), focus: sourceLayout.focus ?? moving.first?.id)
        return MergePreview(sourceID: source.id, targetID: target.id, sourceName: source.name, targetName: target.name,
                            sourceWindows: moving, targetWindows: existing, sourceLayout: sourceLayout, targetLayout: targetLayout, result: result)
    }
    public func mergeSpaces(_ sourceID: String, into targetID: String, expectedSource: Set<WindowIdentity>? = nil, expectedTarget: Set<WindowIdentity>? = nil) throws {
        guard sourceID != targetID else { return }
        try organize("Fusionar espacios") {
            guard let source = self.map.spaces.first(where: { $0.id == sourceID }), let target = self.map.spaces.first(where: { $0.id == targetID }),
                  source.nativeWindow == nil, target.nativeWindow == nil, source.workspace != target.workspace else { throw GridError.invalid("Seleccioná dos espacios normales diferentes") }
            let moving = self.contents(of: source), existing = self.contents(of: target)
            guard !moving.isEmpty else { throw GridError.invalid("El espacio de origen está vacío") }
            if let expectedSource, expectedSource != Set(moving.map(\.identity)) { throw GridError.invalid("Las ventanas cambiaron desde la previsualización; revisá la fusión") }
            if let expectedTarget, expectedTarget != Set(existing.map(\.identity)) { throw GridError.invalid("Las ventanas cambiaron desde la previsualización; revisá la fusión") }
            let sourceLayout = try self.snapshot(source), targetLayout = try self.snapshot(target)
            let focus = sourceLayout.focus.flatMap { id in moving.contains(where: { $0.id == id }) ? id : nil } ?? moving.first?.id
            let merged = try targetLayout.merging(sourceLayout, sourceOwners: Set(moving.map(\.identity)),
                targetOwners: Set(self.windows.filter { $0.workspace == target.workspace }.map(\.identity)), focus: focus)
            for window in moving { try self.backend.moveVerified(window: window.identity, workspace: target.workspace) }
            let json = try merged.json()
            try self.backend.restore(workspace: target.workspace, snapshot: json)
            self.editMap { $0.layouts[target.id] = json }
            self.markEdited(source.id); self.markEdited(target.id)
            if let desktop = self.observed {
                let visible = desktop.displays.first { self.currentSpace(on: $0)?.id == target.id }
                let preferred = desktop.displays.first { $0.id == target.preferredDisplay }
                    ?? desktop.displays.first { self.role($0) == target.preferredRole }
                if let display = visible ?? preferred ?? desktop.displays.first { try self.show(target, on: display) }
            }
        }
    }
    public func arrange(_ spaceID: String, layout: String, orientation: String) throws {
        guard ["tiles", "accordion"].contains(layout), ["h", "v"].contains(orientation) else { throw GridError.invalid("Invalid arrangement") }
        try organize("Cambiar distribución") {
            guard let space = self.map.spaces.first(where: { $0.id == spaceID }), space.nativeWindow == nil else { throw GridError.stale }
            var saved = try self.snapshot(space); saved.tree.layout = layout; saved.tree.orientation = orientation
            try self.backend.restore(workspace: space.workspace, snapshot: saved.json()); self.markEdited(spaceID)
            self.recordUserPlaced(self.contents(of: space).map(\.identity))
        }
    }
    public func reorderWindow(_ identity: WindowIdentity, before target: WindowIdentity) throws {
        guard identity != target else { return }
        try organize("Ordenar ventanas", moving: identity) {
            guard let window = self.windows.first(where: { $0.identity == identity }), let other = self.windows.first(where: { $0.identity == target }),
                  !window.nativeFullscreen, !other.nativeFullscreen, let space = self.map.spaces.first(where: { $0.workspace == other.workspace && $0.nativeWindow == nil }) else { throw GridError.stale }
            guard !window.floating, !other.floating else { throw GridError.invalid("Mové las ventanas flotantes al casillero; su posición se conserva por separado") }
            if window.workspace != other.workspace {
                if let source = self.map.spaces.first(where: { $0.workspace == window.workspace && $0.nativeWindow == nil }) { self.markEdited(source.id) }
                try self.backend.moveVerified(window: identity, workspace: other.workspace)
            }
            var saved = try self.snapshot(space)
            func leaf(_ node: LayoutNode, matching identity: WindowIdentity) -> LayoutNode? {
                if node.id == identity.id && node.pid == identity.pid { return node }
                return (node.children ?? []).compactMap { leaf($0, matching: identity) }.first
            }
            func shareParent(_ node: LayoutNode) -> Bool {
                let children = node.children ?? []
                if children.contains(where: { $0.id == identity.id }) && children.contains(where: { $0.id == target.id }) { return true }
                return children.contains(where: shareParent)
            }
            guard var incoming = leaf(saved.tree, matching: identity), let destination = leaf(saved.tree, matching: target) else { throw GridError.stale }
            if window.workspace != other.workspace || !shareParent(saved.tree) { incoming.weight = destination.weight }
            func removing(_ node: LayoutNode) -> LayoutNode {
                var node = node; node.children = node.children?.filter { $0.id != identity.id }.map(removing); return node
            }
            func inserting(_ node: LayoutNode) -> LayoutNode {
                var node = node
                if var children = node.children {
                    if let index = children.firstIndex(where: { $0.id == target.id }) { children.insert(incoming, at: index) }
                    else { children = children.map(inserting) }
                    node.children = children
                }
                return node
            }
            saved.tree = inserting(removing(saved.tree)); try self.backend.restore(workspace: space.workspace, snapshot: saved.json()); self.markEdited(space.id)
            self.recordUserPlaced([identity])
        }
    }
}
