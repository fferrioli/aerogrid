import AppKit
import SwiftUI
import ServiceManagement
import GridCore

final class AppModel: ObservableObject {
    private var cachedBoards: DisplayBoards?
    @Published var configuration: Configuration { didSet { cachedBoards = nil } }
    @Published var desktop: Desktop? { didSet { cachedBoards = nil } }
    @Published var state = RuntimeState() { didSet { cachedBoards = nil } }
    @Published var message = "Iniciando AeroGrid…"
    @Published var organizationError: String?
    @Published private(set) var removalNotice: String?
    private var removalGeneration = 0
    @Published private(set) var setups: [Setup] = []
    @Published private(set) var missingBundleIDs: [String] = []
    @Published private(set) var gestureReading: GestureReading?
    @Published private(set) var paused = false { didSet { if paused { input.reset() } } }
    @Published private(set) var pauseChanging = false
    private var gate = ReconciliationGate()
    /// Mirrors the gate for the engine queue, so a background refresh admitted just before a lock skips once it runs.
    private let reconciliationOpen = LockedFlag(true)
    private var sessionInactive = false
    private var notifiedLocked = false
    private var screensAsleep = false
    private var managementNeedsSync = true
    private var backendLaunchPolicy = BackendLaunchPolicy()
    private var shuttingDown = false
    private var leavingBackendRunning = false
    @Published var testingGestures = false {
        didSet {
            guard oldValue != testingGestures else { return }
            if !testingGestures { input.configuration = configuration }
            gestureReading = nil
            input.reset()
        }
    }
    @Published private(set) var recordingLocalDiagnostics: Bool
    @Published var recordingGesturePackets = false {
        didSet {
            input.onPacket = nil
            if recordingGesturePackets && recordingLocalDiagnostics {
                gesturePackets.setEnabled(true)
                input.onPacket = { [weak self] in self?.gesturePackets.json($0) }
            } else if oldValue { gesturePackets.setEnabled(false, discardPending: !recordingLocalDiagnostics) }
        }
    }
    @Published var inputReady = false {
        didSet { if !inputReady && testingGestures { testingGestures = false } }
    }
    @Published var backendReady = false
    @Published var moveMode = false
    @Published var overviewVisible = false
    let directory: URL
    private let store: Store
    private var engine: DynamicEngine
    private let backend: AeroSpaceBackend
    private let management: WindowManagerControl
    private var isPreview = false
    var previewSource: PreviewSession.Discover = WindowCapture.discover
    @MainActor lazy var previewPreferences = PreviewPreferences(defaults: isPreview ? nil : .standard)
    private let input: GestureInput
    private let queue = DispatchQueue(label: "AeroGrid.engine", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var nativeRefresh: DispatchWorkItem?
    private var busy = false
    var hasPendingWork: Bool { busy || !pendingOperations.isEmpty }
    private var pendingOperations: [(action: DiagnosticAction, submittedAt: TimeInterval, feedback: Bool, control: Bool, completion: ((Error?) -> Void)?, work: (DynamicEngine) throws -> Void)] = []
    private var notifications: [NSObjectProtocol] = []
    private var hud: NSPanel?
    private var navigationPanels: [NSPanel] = []
    private var hudGeneration = 0
    private var hudScheduled = false
    var resizeOverview: ((CGSize) -> Void)?
    @Published var navigationHints: [String: NavigationHint] = [:]
    private var overviewWindowID: UInt32?
    private var topologySettlesAt = Date.distantPast
    var showSettings: (() -> Void)?
    var settingsDirty = false
    var savingSettings = false
    var showOverview: (() -> Void)?
    var closeOverview: ((Bool) -> Void)?
    @Published var organizingDrag = false
    @Published var editingOrganization = false
    var organizationMenuOpen = false
    @Published var gestureSelection: NavigationSelection?
    @Published var keyboardSelection: NavigationSelection?
    @Published var organizerSearch: OrganizerSearch?
    var organizerDisplayID: String?
    private var gestureScope: Scope?
    var diagnosticsDirectory: URL { directory.appendingPathComponent(DiagnosticLogFile.directoryName, isDirectory: true) }
    private let diagnostics: DiagnosticHistory
    private let diagnosticsPreference = DiagnosticsPreference(defaults: .standard)
    private lazy var gesturePackets = BufferedLog(url: diagnosticsDirectory.appendingPathComponent("gesture-packets.jsonl"), limit: 16 * 1024 * 1024)
    private var lastHealth: HealthStatus?
    private var healthFileCurrent = false
    private var committingGesture = false
    private var deferredContacts: [ContactGestureEvent] = []
    @Published var organizationWindowToMove: WindowIdentity?
    @Published var draggedWindow: WindowIdentity?
    @Published var draggedSpace: String?
    @Published var mergePreview: MergePreview?
    @Published var reunitePreview: ReunitePreview?
    init(fixture: (URL, FixtureSession.Request)? = nil) throws {
        directory = fixture?.0 ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/AeroGrid")
        store = try Store(directory: directory)
        let enabled = fixture != nil || diagnosticsPreference.enabled
        recordingLocalDiagnostics = enabled
        diagnostics = DiagnosticHistory(directory: directory.appendingPathComponent(DiagnosticLogFile.directoryName, isDirectory: true), enabled: enabled)
        let config: Configuration
        if let (_, request) = fixture {
            let role = request.display.builtin ? "builtin" : "external"
            var isolated = Configuration(backendPath: FixtureSession.backend)
            let cell = Cell(id: request.workspace, row: 0, column: 0, name: "Fixture", workspace: request.workspace)
            let reserve = request.workspace + "-laptop"
            let dormant = Cell(id: reserve, row: 0, column: 8, name: "Dormant fixture", workspace: reserve)
            isolated.grids = [GridCore.Grid(id: "fixture", name: "Fixture", displayRole: role, columns: 9, cells: [cell, dormant])]
            isolated.displayAssignments = [role: request.display.id]
            config = isolated
        } else {
            config = try store.load(Configuration.self, name: "config.json") ?? Configuration(backendPath: FixtureSession.backend)
        }
        try config.validate()
        let saved = try store.load(RuntimeState.self, name: "state.json") ?? RuntimeState()
        configuration = config
        setups = try store.loadSetups()
        backend = AeroSpaceBackend(path: config.backendPath); management = backend
        backend.diagnosticHistory = diagnostics
        if let (_, request) = fixture { backend.filterDesktop = request.fixtureDesktop }
        paused = try store.load(WindowManagerPreferences.self,name:"control.json")?.paused ?? false
        engine = try DynamicEngine(configuration: config, state: saved, backend: backend, store: store)
        if fixture == nil {
            // Without a kernel boot session to check the backend against, a backend restart could pass for a reboot.
            if let boot = LoginSession.kernelBootSession() {
                engine.verifiedBootSession = boot
                engine.newBootPlaceRestoreInterval = 300
            }
            if let login = LoginSession.consoleLoginDate() {
                let deadline = login.addingTimeInterval(300)
                engine.placeRestoreDeadline = Date() < deadline ? deadline : nil
            }
        }
        input = GestureInput(configuration: config)
        try store.save(config, name: "config.json")
        input.target = { [weak self] in
            guard let self else { return nil }
            return self.targetDisplay(using: self.input.configuration.targeting)
        }
        input.shouldSuppressScroll = { [weak self] in
            guard let self else { return false }
            return !self.paused && !self.pauseChanging && !self.testingGestures && self.backendReady && !self.organizingDrag && !self.editingOrganization && !self.organizationMenuOpen
        }
        input.onTapDisabled = { [weak self] in self?.diagnostics.event("input-tap", ["event": "disabled"], repeating: "input-tap-disabled") }
        input.onSwipe = { [weak self] swipe in self?.handle(swipe) }
        input.onContact = { [weak self] event in self?.handleContact(event) }
    }
    init(preview: Desktop, previewConfiguration: Configuration? = nil, previewMap: SpaceMap? = nil) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("aerogrid-preview-\(UUID().uuidString)")
        store = try Store(directory:directory)
        recordingLocalDiagnostics = false
        diagnostics = DiagnosticHistory(directory: directory, enabled: false)
        let config = previewConfiguration ?? Configuration(backendPath:"/usr/bin/false")
        configuration = config; backend = AeroSpaceBackend(path:config.backendPath)
        management = OrganizerSandboxManagement(); isPreview = true
        var map = previewMap ?? SpaceMap(configuration:config)
        try map.migrateSpatial(configuration:config,desktop:preview)
        var layouts:[String:LayoutSnapshot] = [:]
        for space in map.spaces {
            let members = (preview.windows ?? []).filter { $0.workspace == space.workspace && !$0.nativeFullscreen }
            if let first = members.first {
                let snapshot = LayoutSnapshot(boot:first.boot,tree:.root(members.map { LayoutNode(id:$0.id,pid:$0.pid) }))
                layouts[space.workspace] = snapshot; map.layouts[space.id] = try snapshot.json()
            }
        }
        var initial = RuntimeState(); initial.dynamicMap = map; initial.lastDesktop = preview
        engine = try DynamicEngine(configuration:config,state:initial,backend:OrganizerSandboxBackend(preview,layouts:layouts))
        input = GestureInput(configuration:config)
        state = engine.state; desktop = preview; backendReady = true; message = "Sandbox · no modifica el escritorio"
    }
    func start() {
        var startup = ["event": "started"]
        if let revision = Bundle.main.object(forInfoDictionaryKey: "AeroGridRevision") as? String, UpdateCandidate.validRevision(revision) {
            startup["revision"] = revision
        }
        diagnostics.event("lifecycle", startup)
        launchBackend()
        if !AXIsProcessTrusted() {
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        }
        inputReady = !paused && input.start()
        writeHealth()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: 2)
        timer.setEventHandler { [weak self] in self?.refresh() }
        timer.resume(); self.timer = timer
        notifications.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.scheduleNativeRefresh(after: 0.45)
        })
        notifications.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.diagnostics.event("lifecycle", ["event": "display-parameters-changed"], repeating: "display-parameters-changed")
            self?.input.reset()
            self?.endDrag()
            self?.closeOverview?(true)
            self?.topologySettlesAt = Date().addingTimeInterval(0.8)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self?.refresh() }
        })
        for (name, locked) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            notifications.append(DistributedNotificationCenter.default().addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in
                self?.notifiedLocked = locked
                self?.refresh()
            })
        }
        for (name, asleep) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false)] {
            notifications.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.screensAsleep = asleep
                self?.refresh()
            })
        }
        for (name, inactive) in [(NSWorkspace.sessionDidResignActiveNotification, true), (NSWorkspace.sessionDidBecomeActiveNotification, false)] {
            notifications.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.sessionInactive = inactive
                self?.refresh()
            })
        }
        notifications.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.recover() })
        notifications.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.input.reset() })
        notifications.append(DistributedNotificationCenter.default().addObserver(forName: .init("local.AeroGrid.action"), object: nil, queue: .main) { [weak self] notification in
            guard let args = notification.userInfo?["arguments"] as? [String] else { return }
            self?.externalAction(args)
        })
    }
    func stop() {
        nativeRefresh?.cancel()
        timer?.cancel(); input.stop(); deferredContacts.removeAll(); pendingOperations.removeAll()
        diagnostics.event("lifecycle", ["event": "stopped"])
        diagnostics.flush()
        if recordingGesturePackets { gesturePackets.flush() }
    }
    func setLocalDiagnostics(_ enabled: Bool) {
        guard !isPreview, enabled != recordingLocalDiagnostics else { return }
        diagnosticsPreference.setEnabled(enabled)
        diagnostics.setEnabled(enabled)
        recordingLocalDiagnostics = enabled
        if !enabled { recordingGesturePackets = false }
        if enabled {
            diagnostics.event("lifecycle", ["event": "recording-enabled"])
            lastHealth = nil
            writeHealth()
            refresh()
        }
    }
    func targetDisplay() -> String? { targetDisplay(using: configuration.targeting) }
    private func targetDisplay(using targeting: Targeting) -> String? {
        if targeting == .focused { return desktop?.displays.first { $0.monitor == desktop?.focusedMonitor }?.id }
        let point = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }),
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
    func grid(for display: Display) -> GridCore.Grid? {
        guard let desktop else { return nil }
        if let g = configuration.grids.first(where: { $0.cells.contains { $0.workspace == desktop.visible[display.monitor] } }) { return g }
        return configuration.grids.first { $0.id == state.activeGrids[display.id] } ?? configuration.grids.first { $0.displayRole == (display.builtin ? "builtin" : "external") }
    }
    private func perform(_ name: String, cells: [String] = [], display: String? = nil, window: WindowIdentity? = nil,
                         direction: Direction? = nil, scope: Scope? = nil, destinations: [String: NavigationAnchor]? = nil,
                         feedback: Bool = true, coalesce: Bool = false, control: Bool = false,
                         completion: ((Error?) -> Void)? = nil, _ work: @escaping (DynamicEngine) throws -> Void) {
        let aliases = diagnostics.aliases
        var action = DiagnosticAction(name: name, outcome: "submitted")
        if diagnostics.enabled {
            action.cells = cells.isEmpty ? nil : cells.map { aliases.id("cell", $0) }
            action.display = display.map { aliases.id("display", $0) }
            action.window = window.map(aliases.window)
            action.direction = direction?.rawValue
            action.scope = scope?.rawValue
            action.destinations = destinations.map { anchors in
                Dictionary(uniqueKeysWithValues: anchors.map { display, anchor in
                    (aliases.id("display", display), DiagnosticAction.Destination(cell: aliases.id("cell", anchor.spaceID),
                        x: anchor.x, y: anchor.y, rect: anchor.frame))
                })
            }
        }
        perform(action, submittedAt: ProcessInfo.processInfo.systemUptime, feedback: feedback, coalesce: coalesce,
                control: control, completion: completion, work)
    }
    private func perform(_ action: DiagnosticAction, submittedAt: TimeInterval, feedback: Bool, coalesce: Bool = false,
                         control: Bool, completion: ((Error?) -> Void)?, _ work: @escaping (DynamicEngine) throws -> Void) {
        guard control || (!paused && !pauseChanging) else {
            recordRejected(action, reason: "paused")
            completion?(GridError.unavailable("AeroGrid está en pausa")); return
        }
        if busy {
            // Polling can be skipped; user actions must survive a refresh already in progress.
            guard !coalesce else { return }
            guard control || pendingOperations.count < 8 else {
                message = "Esperá a que termine el cambio antes de continuar."
                recordRejected(action, reason: "queueFull"); writeHealth(); completion?(GridError.unavailable(message))
                return
            }
            pendingOperations.append((action, submittedAt, feedback, control, completion, work))
            return
        }
        busy = true
        queue.async {
            let operation = self.diagnostics.enabled ? UUID() : nil
            let startedAt = ProcessInfo.processInfo.systemUptime
            self.backend.diagnosticOperation = operation
            var error: Error?
            do { try work(self.engine) } catch let failure { error = failure }
            self.backend.diagnosticOperation = nil
            let events = self.engine.consumeDiagnosticEvents()
            let observed = self.engine.observed, state = self.engine.state
            if let operation, self.diagnostics.enabled {
                self.recordOperation(action, operation: operation, submittedAt: submittedAt, startedAt: startedAt,
                                     error: error, events: events)
            }
            let recoveryNotice = error == nil ? self.engine.consumeRecoveryNotice() : nil
            let hints = self.engine.navigationHints()
            DispatchQueue.main.async {
                self.busy = false
                if self.overviewVisible, error == nil, self.state.dynamicMap?.undo.last != state.dynamicMap?.undo.last {
                    self.showRemovalNotice(action: action.name, change: state.dynamicMap?.undo.last)
                }
                if self.state != state { self.state = state }
                if self.desktop != observed {
                    self.previewPreferences.cache.retain(Set((observed?.windows ?? []).map(\.identity)))
                    self.desktop = observed
                }
                if self.navigationHints != hints { self.navigationHints = hints }
                if let selection = self.gestureSelection, let map = state.dynamicMap, let observed,
                   (try? selection.validate(map:map,configuration:self.configuration,desktop:observed)) == nil {
                    self.diagnostics.event("gesture-navigation", ["event": "selection-stale"], repeating: "gesture-selection-stale")
                    self.handleContact(.cancelled)
                }
                if let error {
                    if self.message != error.localizedDescription { self.message = error.localizedDescription }
                    // A transient launch or polling error belongs to service status.
                    // Keeping it as an organization error masks the recovered map indefinitely.
                    if action.name != "refresh" && self.organizationError != self.message { self.organizationError = self.message }
                    if feedback && !self.overviewVisible { self.showHUD(self.message) }
                } else {
                    if !self.backendReady { self.backendReady = true }
                    if (feedback || recoveryNotice != nil) && self.organizationError != nil { self.organizationError = nil }
                    let message = recoveryNotice ?? (self.paused ? "AeroGrid en pausa" : (observed?.displays.count == 1 ? "1 pantalla conectada" : "\(observed?.displays.count ?? 0) pantallas conectadas"))
                    if self.message != message { self.message = message }
                }
                if !self.gate.isOpen(at: ProcessInfo.processInfo.systemUptime), self.message != self.restMessage { self.message = self.restMessage }
                self.writeHealth()
                if events.contains(where: { $0.kind == .fullscreenDoubt && $0.reason == "windowed" && $0.count == 1 }) {
                    self.scheduleNativeRefresh(after: 0.25)
                }
                completion?(error)
                while !self.pendingOperations.isEmpty {
                    let next = self.pendingOperations.removeFirst()
                    if (self.paused || self.pauseChanging) && !next.control {
                        self.recordRejected(next.action, reason: "paused")
                        next.completion?(GridError.unavailable("AeroGrid está en pausa")); continue
                    }
                    self.perform(next.action, submittedAt: next.submittedAt, feedback: next.feedback,
                                 control: next.control, completion: next.completion, next.work)
                    break
                }
            }
        }
    }
    private func showRemovalNotice(action: String, change: OrganizationUndo?) {
        removalGeneration += 1
        removalNotice = nil
        guard action != "undo", let change else { return }
        if action == "setWindowMode" {
            removalNotice = "Ventana · \(change.label)"
        } else if action == "removeEmptySpace" {
            removalNotice = "Espacio eliminado"
        } else if change.before.spaces.contains(where: { old in
            old.createdForWindow == true && !change.after.spaces.contains { $0.id == old.id }
        }) {
            removalNotice = "Espacio temporal retirado"
        } else { return }
        let generation = removalGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.removalGeneration == generation { self?.removalNotice = nil }
        }
    }
    private func recordRejected(_ action: DiagnosticAction, reason: String) {
        var action = action
        action.outcome = reason
        diagnostics.event("action", action)
    }
    private func recordOperation(_ action: DiagnosticAction, operation: UUID, submittedAt: TimeInterval,
                                 startedAt: TimeInterval, error: Error?, events: [EngineDiagnosticEvent]) {
        let history = diagnostics
        var summary = action
        summary.outcome = DiagnosticAction.outcome(error)
        summary.queueMs = Int((startedAt - submittedAt) * 1_000)
        summary.elapsedMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000)
        if action.name != "refresh" || error != nil || !events.isEmpty {
            let repeated = action.name == "refresh" && error != nil ? "refresh:\(summary.outcome)" : nil
            history.event("action", summary, operation: operation, repeating: repeated)
        }
        for event in events { history.event("reconciliation", DiagnosticReconciliation(event, aliases: history.aliases), operation: operation) }
        let snapshot = DiagnosticSnapshot(map: engine.map, configuration: engine.configuration,
            desktop: engine.observed, activeGrids: engine.state.activeGrids, aliases: history.aliases)
        history.observe(.map, snapshot, operation: operation)
    }
    // A native transition can start just after a regular poll. Re-check it
    // without installing a faster repeating timer or bypassing the lock gate.
    private func scheduleNativeRefresh(after delay: TimeInterval) {
        guard !isPreview, !paused, !shuttingDown else { return }
        nativeRefresh?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.refresh() }
        nativeRefresh = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }
    func refresh() {
        guard !shuttingDown else { return }
        let reopened = isPreview ? false : updateGate()
        if reconciliationDecision(open: gate.isOpen(at: ProcessInfo.processInfo.systemUptime), reopened: reopened) == .recover { recover(); return }
        guard !pauseChanging, Date() >= topologySettlesAt else { return }
        if isPreview {
            perform("refresh", feedback:false,coalesce:true) { try $0.refresh() }
            return
        }
        launchBackend()
        if paused {
            if input.running { input.stop() }
            if inputReady { inputReady = false }
        } else if !AXIsProcessTrusted() {
            if inputReady || input.running { input.stop() }
            if inputReady { inputReady = false }
        } else if !input.running {
            inputReady = input.start()
        } else {
            if !inputReady { inputReady = true }
        }
        guard reconciliationDecision(open: gate.isOpen(at: ProcessInfo.processInfo.systemUptime), reopened: false) == .refresh else {
            if message != restMessage { message = restMessage }
            writeHealth(); return
        }
        guard gestureSelection == nil, !organizingDrag, !editingOrganization, !organizationMenuOpen else { return }
        let desiredPause = paused, syncManagement = managementNeedsSync || paused
        perform("refresh", feedback:false,coalesce:true,control:true) { engine in
            do {
                if syncManagement { try WindowManagerSession.setPaused(desiredPause,backend:self.management) }
                if !desiredPause && self.reconciliationOpen.value { try engine.refresh() }
                DispatchQueue.main.async { self.managementNeedsSync = false }
            } catch {
                DispatchQueue.main.async {
                    if self.backendReady {
                        self.backendReady = false
                        self.previewPreferences.cache.clear()
                    }
                    self.managementNeedsSync = true
                }
                throw error
            }
        }
    }
    func refreshFixture() {
        _ = updateGate()
        guard reconciliationOpen.value else { return }
        perform("refresh", feedback: false) { try $0.refresh() }
    }
    func openFixtureSpace(_ id: String, display: String) {
        _ = updateGate()
        guard reconciliationOpen.value else { return }
        openSpace(id, displayID: display, feedback: false)
    }
    func navigate(_ direction: Direction, scope: Scope, displayID: String? = nil) {
        let id = displayID ?? targetDisplay()
        perform("navigate", display: id, direction: direction, scope: scope) { try $0.navigate(direction, scope: scope, displayID: id) }
    }
    func jump(gridID: String, cellID: String, displayID: String?) {
        let move = moveMode
        let window = overviewWindowID
        perform(move ? "moveFocusedWindow" : "jump", cells: [cellID], display: displayID) { engine in
            if move {
                guard let window else { throw GridError.unavailable("Focus an application window, then open the grid overview") }
                try engine.moveFocusedWindow(gridID: gridID, cellID: cellID, windowOverride: window)
                try engine.refresh()
            }
            else { try engine.jump(gridID: gridID, cellID: cellID, displayID: displayID) }
        }
    }
    func captureWindowForOverview(_ completion: @escaping () -> Void) {
        guard isPreview || (sessionReady && Date() >= topologySettlesAt) else { completion(); return }
        perform("refresh", feedback: false, completion: { [weak self] error in
            if let self, error == nil {
                let focused = self.desktop?.windows?.first { $0.id == self.desktop?.focusedWindow }
                if focused?.bundleID != "local.AeroGrid" { self.overviewWindowID = focused?.id }
            }
            completion()
        }) { engine in
            guard self.isPreview || self.reconciliationOpen.value else { return }
            try engine.refreshForOverview()
        }
    }
    func selectGrid(offset: Int, displayID: String? = nil) { let id = displayID ?? targetDisplay(); perform("selectGrid", display: id) { try $0.selectGrid(offset: offset, displayID: id) } }
    func cycleWindow(offset: Int, displayID: String? = nil) { let id = displayID ?? targetDisplay(); perform("cycleWindow", display: id) { try $0.cycleWindow(offset: offset, displayID: id); try $0.refresh() } }
    func saveProfile() { let id = targetDisplay(); perform("saveProfile", display: id) { try $0.saveProfile(displayID: id) } }
    func apply(_ config: Configuration, completion: ((Error?) -> Void)? = nil) {
        guard !pauseChanging else { completion?(GridError.unavailable("Esperá a que termine la pausa.")); return }
        if testingGestures { testingGestures = false }
        let shouldRefresh = !paused
        perform("applyConfiguration", feedback:false,control:true,completion:completion) { engine in
            try engine.updateConfiguration(config)
            self.backend.path = config.backendPath
            DispatchQueue.main.async { self.configuration = config; self.input.configuration = config }
            if shouldRefresh { try engine.refresh() }
        }
    }
    var sessionReady: Bool { gate.isOpen(at: ProcessInfo.processInfo.systemUptime) }
    private var restMessage: String {
        gate.reason == "locked" ? "En reposo · pantalla bloqueada" : "En reposo · pantalla apagada"
    }
    private func updateGate() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        let previous = gate.reason
        // The session dictionary omits CGSSessionScreenIsLocked while unlocked, so when it is readable it decides:
        // a lost screenIsUnlocked notification must not keep the gate closed. The notifications only trigger a tick.
        let locked: Bool
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any] {
            locked = session["CGSSessionScreenIsLocked"] as? Bool ?? false
        } else {
            locked = notifiedLocked
        }
        let wasOpen = gate.isOpen(at: now)
        let reopened = gate.update(locked: locked || sessionInactive, screensAsleep: screensAsleep, at: now)
        reconciliationOpen.value = gate.isOpen(at: now)
        if previous != gate.reason || reopened { diagnostics.event("gate", ["state": gate.reason ?? "open"]) }
        if wasOpen && !gate.isOpen(at: now) {
            if testingGestures { testingGestures = false }
            // Like a topology change: no gesture, drag or organizer survives into a locked or dark session.
            input.reset(); handleContact(.cancelled); deferredContacts.removeAll()
            endDrag(); closeOverview?(true)
            MainActor.assumeIsolated { previewPreferences.cache.clear() }
        }
        return reopened
    }
    func recover() {
        diagnostics.event("lifecycle", ["event": "recover-requested"], repeating: "recover-requested")
        managementNeedsSync = true
        guard isPreview || gate.isOpen(at: ProcessInfo.processInfo.systemUptime) else {
            return
        }
        launchBackend(); inputReady = !paused && input.start(); refresh()
    }
    func setPaused(_ value:Bool) {
        guard value != paused, !pauseChanging else { return }
        MainActor.assumeIsolated { previewPreferences.cache.clear() }
        pauseChanging = true; testingGestures = false; input.stop(); inputReady = false; deferredContacts.removeAll(); closeOverview?(false); endDrag()
        perform(value ? "pause" : "resume", control:true,completion:{ [weak self] error in
            guard let self else { return }
            self.pauseChanging = false
            if error == nil {
                self.paused = value; self.managementNeedsSync = false
                self.message = value ? "AeroGrid en pausa" : "AeroGrid activo"
            } else { self.backendReady = false; self.managementNeedsSync = true }
            if !self.paused && !self.isPreview { self.inputReady = self.input.start() }
            self.writeHealth()
        }) { engine in
            try WindowManagerSession.setPaused(value,backend:self.management) {
                if !value { try engine.refresh() }
                try self.store.save(WindowManagerPreferences(paused:value),name:"control.json")
            }
        }
    }
    func prepareToQuit(preservingBackend: Bool = false, _ completion:@escaping () -> Void) {
        diagnostics.event("lifecycle", ["event": "stopping"])
        shuttingDown = true
        leavingBackendRunning = preservingBackend
        pauseChanging = true; input.stop(); deferredContacts.removeAll(); pendingOperations.removeAll(); closeOverview?(false)
        queue.async {
            let stopBackend = !preservingBackend && !self.isPreview && self.ownsBackend
            if stopBackend { try? self.backend.setManagementEnabled(false) }
            DispatchQueue.main.async {
                if stopBackend {
                    for app in NSRunningApplication.runningApplications(withBundleIdentifier:"local.AeroGrid.Backend") { app.terminate() }
                }
                completion()
            }
        }
    }
    func requestPermission() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    func openTrackpadSettings() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Trackpad-Settings.extension")!) }
    private var ownsBackend: Bool {
        backend.path == FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/AeroGrid Backend.app/Contents/Resources/aerospace").path
    }
    func launchBackend() {
        guard !isPreview, !shuttingDown, ownsBackend else { return }
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier:"local.AeroGrid.Backend").isEmpty
        guard backendLaunchPolicy.request(at:ProcessInfo.processInfo.systemUptime,running:running) else { return }
        diagnostics.event("lifecycle", ["event": "backend-launch-requested"])
        managementNeedsSync = true; backendReady = false
        message = "Iniciando el servicio de AeroGrid…"
        let options = NSWorkspace.OpenConfiguration(); options.activates = false
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/AeroGrid Backend.app")
        NSWorkspace.shared.openApplication(at:url,configuration:options) { [weak self] application, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.shuttingDown {
                    if !self.leavingBackendRunning { application?.terminate() }
                    return
                }
                self.diagnostics.event("lifecycle", ["event": error == nil ? "backend-launched" : "backend-launch-failed"])
                guard error != nil else { return }
                self.message = "No se pudo iniciar el servicio de AeroGrid. Usá Recuperar."
                self.writeHealth()
            }
        }
    }
    func setLogin(_ enabled: Bool) throws {
        if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        objectWillChange.send()
        if SMAppService.mainApp.status == .requiresApproval {
            throw GridError.unavailable("Autorizá AeroGrid en Ajustes del Sistema → General → Ítems de inicio.")
        }
    }
    var loginEnabled: Bool { SMAppService.mainApp.status == .enabled }
    func exportConfig() throws {
        let panel = NSSavePanel(); panel.nameFieldStringValue = "AeroGrid-config.json"
        if panel.runModal() == .OK, let url = panel.url {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(configuration).write(to: url, options: .atomic)
        }
    }
    func importConfig() throws -> Configuration? {
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            let config = try JSONDecoder().decode(Configuration.self, from: Data(contentsOf: url))
            try config.validate()
            return config
        }
        return nil
    }
    /// The event tap can try the unsaved draft, but only the settings view
    /// receives those events. Neither the engine nor the store sees the draft.
    func testGestures(using draft: Configuration) {
        guard !paused, !pauseChanging, inputReady else { return }
        if !testingGestures {
            input.configuration = draft
            testingGestures = true
        } else if input.configuration != draft {
            input.configuration = draft
            gestureReading = nil
            input.reset()
        }
    }

    var gestureInputConfiguration: Configuration { input.configuration }

    private func handle(_ swipe: RecognizedSwipe) {
        guard !testingGestures else { return }
        let binding = configuration.bindings.first {
            $0.fingers == swipe.fingers && $0.modifiers == swipe.modifiers && $0.direction == swipe.direction
        }
        guard !paused, !pauseChanging, backendReady, organizerSearch == nil, !editingOrganization, !organizingDrag, !organizationMenuOpen, let binding else { return }
        switch binding.action {
        case "navigate": break // Contact sessions preview now and commit on explicit lift.
        case "next-grid": selectGrid(offset: 1, displayID: swipe.displayID)
        case "previous-grid": selectGrid(offset: -1, displayID: swipe.displayID)
        case "next-window": cycleWindow(offset: 1, displayID: swipe.displayID)
        case "previous-window": cycleWindow(offset: -1, displayID: swipe.displayID)
        case "overview": showOverview?()
        default: break
        }
    }
    func handleContact(_ event: ContactGestureEvent) {
        if testingGestures {
            switch event {
            case .step(let swipe):
                gestureReading = GestureReading(swipe, inverted: input.configuration.invert)
                return
            case .ended: return
            case .cancelled: break
            }
        }
        if committingGesture {
            if case .cancelled = event {
                // Discard only the interrupted contact; completed gestures already queued survive.
                if let end = deferredContacts.lastIndex(where: { if case .ended = $0 { return true }; return false }) {
                    deferredContacts = Array(deferredContacts.prefix(through:end))
                } else { deferredContacts.removeAll() }
                diagnostics.event("gesture-navigation", ["event": "cancelled-during-commit"], repeating: "gesture-cancelled-during-commit")
            }
            else if deferredContacts.count < 64 { deferredContacts.append(event) }
            else {
                deferredContacts.removeAll(); message = "Esperá a que termine el cambio antes de continuar"
                diagnostics.event("gesture-navigation", ["event": "contact-queue-full"], repeating: "gesture-contact-queue-full")
            }
            return
        }
        switch event {
        case .cancelled:
            if gestureSelection != nil {
                diagnostics.event("gesture-navigation", ["event": "selection-cancelled"], repeating: "gesture-selection-cancelled")
                gestureSelection = nil
            }
            gestureScope = nil; closeNavigationHUD()
        case .ended:
            guard let selection = gestureSelection else { return }
            let scope = gestureScope
            gestureSelection = nil; gestureScope = nil; closeNavigationHUD()
            guard !paused, !pauseChanging, !testingGestures, !selection.isAtOrigin, pendingOperations.count < 8 else { return }
            committingGesture = true
            closeOverview?(false)
            perform("gestureNavigate", display: selection.originDisplayID, scope: scope, destinations: selection.selected,
                    completion: { [weak self] error in
                guard let self else { return }
                self.committingGesture = false
                let waiting = self.deferredContacts; self.deferredContacts.removeAll()
                // Resolve each following gesture against the desktop that actually committed.
                if error == nil { for event in waiting { self.handleContact(event) } }
            }) { engine in
                try engine.commitNavigation(selection)
            }
        case .step(let swipe):
            guard !paused, !pauseChanging, !testingGestures, backendReady, !committingGesture, !organizingDrag, !editingOrganization, organizerSearch == nil, !organizationMenuOpen,
                  let binding = configuration.bindings.first(where: { $0.fingers == swipe.fingers && $0.modifiers == swipe.modifiers && $0.direction == swipe.direction }),
                  binding.action == "navigate", let desktop, let map = state.dynamicMap else { return }
            do {
                var selection = try gestureSelection ?? NavigationSelection(map:map,configuration:configuration,desktop:desktop,scope:binding.scope,displayID:swipe.displayID)
                guard gestureScope == nil || gestureScope == binding.scope else { handleContact(.cancelled); return }
                try selection.validate(map:map,configuration:configuration,desktop:desktop)
                gestureScope = binding.scope
                let moved = selection.step(swipe.direction)
                if !moved && selection.isAtOrigin {
                    diagnostics.event("gesture-navigation", ["event": "boundary", "direction": swipe.direction.rawValue], repeating: "gesture-boundary")
                }
                keyboardSelection = nil
                gestureSelection = selection
                scheduleNavigationHUD()
            } catch {
                diagnostics.event("gesture-navigation", ["event": "selection-failed", "outcome": DiagnosticAction.outcome(error)], repeating: "gesture-selection-failed")
                handleContact(.cancelled); message = error.localizedDescription
            }
        }
    }
    private func externalAction(_ args: [String]) {
        guard !args.isEmpty else { return }
        switch args[0] {
        case "navigate" where args.count >= 3:
            if let d = Direction(rawValue: args[1]), let s = Scope(rawValue: args[2]) { navigate(d, scope: s) }
        case "next-grid": selectGrid(offset: 1)
        case "previous-grid": selectGrid(offset: -1)
        case "next-window": cycleWindow(offset: 1)
        case "previous-window": cycleWindow(offset: -1)
        case "overview": showOverview?()
        case "settings": showSettings?()
        case "jump" where args.count >= 2: openSpace(args[1], displayID: args.count > 2 ? args[2] : targetDisplay())
        case "move-space" where args.count == 3: moveSpace(args[1], to: args[2])
        case "move-window" where args.count == 3:
            if let id = UInt32(args[1]), let window = desktop?.windows?.first(where: { $0.id == id }) { moveWindow(window.identity, to: args[2]) }
        case "arrange" where args.count == 4: arrange(args[1], layout: args[2], orientation: args[3])
        case "reunite" where args.count == 2: reunite(args[1])
        case "restore-places": restorePlaces()
        case "apply-setup" where args.count == 2: applySetup(id: args[1])
        case "undo": undoOrganization()
        case "recover": recover()
        case "permissions": requestPermission()
        case "pause": setPaused(true)
        case "resume": setPaused(false)
        default: message = "Unknown external action"
        }
    }
    var spaces: [Space] { state.dynamicMap?.spaces ?? [] }
    func currentSpace(on display: Display) -> Space? {
        guard let desktop, let map = state.dynamicMap else { return nil }
        return NavigationSelection.current(map: map, display: display, desktop: desktop)
    }
    func windows(in space: Space) -> [WindowInfo] {
        guard let desktop else { return [] }
        return NavigationSelection.contents(space, desktop: desktop)
    }
    func openSpace(_ id: String, displayID: String?, focusing window: WindowIdentity? = nil, feedback: Bool = true) {
        perform("openSpace", cells: [id], display: displayID, window: window, feedback: feedback,
                completion: { [weak self] error in
                    if error == nil { self?.closeOverview?(false) }
                }) { engine in
            try engine.jump(cellID: id, displayID: displayID, focusing: window)
        }
    }
    func useAutomaticName(_ id: String) { perform("useAutomaticName", cells: [id]) { try $0.useAutomaticName(id) } }
    func keepSpace(_ id: String) { perform("keepSpace", cells: [id]) { try $0.keepSpace(id) } }
    func removeEmptySpace(_ id: String) { perform("removeEmptySpace", cells: [id]) { try $0.removeEmptySpace(id) } }
    func renameSpace(_ id: String, name: String) { perform("renameSpace", cells: [id]) { try $0.renameSpace(id, name: name) } }
    func prepareMerge(_ id: String, into target: String) {
        perform("prepareMerge", cells: [id, target], feedback: false) { engine in
            let preview = try engine.makeMergePreview(id, into: target)
            DispatchQueue.main.async {
                var named = preview
                if let source = self.spaces.first(where: { $0.id == id }) { named.sourceName = self.displayName(source) }
                if let destination = self.spaces.first(where: { $0.id == target }) { named.targetName = self.displayName(destination) }
                self.mergePreview = named
            }
        }
    }
    func mergeSpaces(_ preview: MergePreview) {
        perform("mergeSpaces", cells: [preview.sourceID, preview.targetID]) { try $0.mergeSpaces(preview.sourceID, into: preview.targetID,
                                    expectedSource: Set(preview.sourceWindows.map(\.identity)), expectedTarget: Set(preview.targetWindows.map(\.identity))) }
        mergePreview = nil
    }
    func moveSpace(_ id: String, to target: String) { perform("moveSpace", cells: [id, target]) { try $0.moveSpace(id, to: target) } }
    func insertSpace(_ id: String, beside target: String, edge: Direction) { perform("insertSpace", cells: [id, target], direction: edge) { try $0.insertSpace(id,beside:target,edge:edge) } }
    func setWindowMode(_ mode: WindowMode, for window: WindowInfo, requireFocus: Bool = false) {
        guard window.canChangeMode, mode != window.mode else { return }
        if mode == .pinned && !isPreview && !CGPreflightScreenCaptureAccess() && !CGRequestScreenCaptureAccess() {
            let alert = NSAlert()
            alert.messageText = "Para fijar una ventana, permití la grabación de pantalla"
            alert.informativeText = "AeroGrid muestra una vista en vivo solo cuando otra app tapa la ventana. Si preferís usarla sin este permiso, elegí Flotante."
            alert.addButton(withTitle: "Abrir Privacidad y seguridad…")
            alert.addButton(withTitle: "Usar flotante")
            alert.addButton(withTitle: "Cancelar")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
            case .alertSecondButtonReturn: setWindowMode(.floating, for: window, requireFocus: requireFocus)
            default: break
            }
            return
        }
        perform("setWindowMode", window: window.identity, completion: { [weak self] error in
            if error == nil, mode == .floating, let self, self.overviewVisible,
               self.desktop?.visible.values.contains(window.workspace) == true {
                self.overviewWindowID = window.id
            }
        }) { try $0.setWindowMode(mode, for: window, requireFocus: requireFocus) }
    }
    func reportPinFailure() {
        let reason = CGPreflightScreenCaptureAccess()
            ? "No se pudo mostrar la vista en vivo. Volvé a fijar la ventana."
            : "Para fijar la ventana, autorizá Grabación de pantalla para AeroGrid en Privacidad y seguridad."
        organizationError = reason
        if !overviewVisible { showHUD(reason) }
    }
    func activatePin(_ window: WindowInfo, current: LockedFlag, completion: @escaping (Bool) -> Void) {
        guard sessionReady, !overviewVisible, gestureSelection == nil, backendReady else { completion(false); return }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.4
        perform("activatePin", window: window.identity, feedback: false, completion: { [weak self] error in
            guard let self else { completion(false); return }
            completion(error == nil && current.value && self.sessionReady && !self.paused && !self.pauseChanging &&
                       !self.overviewVisible && self.gestureSelection == nil)
        }) { engine in
            // A hover delayed behind a workspace operation must not steal focus later.
            guard current.value, self.reconciliationOpen.value, ProcessInfo.processInfo.systemUptime < deadline else {
                current.value = false
                return
            }
            try engine.activatePinnedWindow(window)
        }
    }
    func readActiveWindow(_ completion: @escaping (WindowInfo?) -> Void) {
        queue.async {
            let desktop = try? self.backend.desktop()
            let window = desktop?.windows?.first { $0.id == desktop?.focusedWindow }
            DispatchQueue.main.async { completion(window) }
        }
    }
    func moveWindow(_ window: WindowIdentity, to target: String) { perform("moveWindow", cells: [target], window: window) { try $0.moveWindow(window, to: target) } }
    func dropWindow(_ window: WindowIdentity, to target: String, layout: String, orientation: String) {
        perform("dropWindow", cells: [target], window: window) { try $0.moveWindow(window, to: target, layout: layout, orientation: orientation) }
    }
    func reorderWindow(_ window: WindowIdentity, before target: WindowIdentity) {
        perform("reorderWindow", window: window) { try $0.reorderWindow(window, before: target) }
    }
    func arrange(_ id: String, layout: String, orientation: String) { perform("arrange", cells: [id]) { try $0.arrange(id, layout: layout, orientation: orientation) } }
    func assignSpace(_ id: String, displayID: String) { perform("assignSpace", cells: [id], display: displayID) { try $0.assignSpace(id, displayID: displayID) } }
    func reunite(_ source: String) { perform("reunite", cells: [source]) { try $0.reunite(sourceID: source) } }
    func prepareReunite(_ source: String) {
        perform("prepareReunite", cells: [source], feedback: false) { engine in
            let preview = try engine.makeReunitePreview(sourceID: source)
            DispatchQueue.main.async { self.reunitePreview = preview }
        }
    }
    func reunite(_ preview: ReunitePreview) {
        perform("reunite", cells: [preview.sourceID]) { try $0.reunite(sourceID: preview.sourceID, expectedOwners: Set(preview.windows.map(\.identity))) }
        reunitePreview = nil
    }
    func restorePlaces() {
        guard isPreview || gate.isOpen(at: ProcessInfo.processInfo.systemUptime) else { return }
        var count = 0
        perform("restorePlaces", completion: { [weak self] error in
            if error == nil { self?.message = count == 0 ? "Todo está en su lugar" : count == 1 ? "Una ventana volvió a su lugar" : "\(count) ventanas volvieron a su lugar" }
        }) { engine in
            guard self.isPreview || self.reconciliationOpen.value else { throw GridError.unavailable("La sesión está en reposo") }
            count = try engine.restorePlaces()
        }
    }
    private func changeSetups(_ action: String, _ change: @escaping (DynamicEngine, inout [Setup]) throws -> Void) {
        var updated: [Setup] = []
        perform(action, completion: { [weak self] error in
            if error == nil { self?.setups = updated }
        }) { engine in
            updated = try self.store.loadSetups()
            try change(engine, &updated)
            try self.store.saveSetups(updated)
        }
    }
    func saveSetup(name: String) {
        guard isPreview || gate.isOpen(at: ProcessInfo.processInfo.systemUptime) else { return }
        changeSetups("saveSetup") { engine, setups in
            guard self.isPreview || self.reconciliationOpen.value else { throw GridError.unavailable("La sesión está en reposo") }
            setups.append(try engine.makeSetup(name: name))
        }
    }
    func applySetup(id: String) {
        guard isPreview || gate.isOpen(at: ProcessInfo.processInfo.systemUptime) else { return }
        var result: SetupApplyResult?
        perform("applySetup", completion: { [weak self] error in
            if error == nil, let result { self?.missingBundleIDs = result.missingBundleIDs }
        }) { engine in
            guard self.isPreview || self.reconciliationOpen.value else { throw GridError.unavailable("La sesión está en reposo") }
            guard let setup = try self.store.loadSetups().first(where: { $0.id == id }) else { throw GridError.stale }
            result = try engine.applySetup(setup)
        }
    }
    func renameSetup(id: String, name: String) {
        changeSetups("renameSetup") { _, setups in
            guard let index = setups.firstIndex(where: { $0.id == id }) else { throw GridError.stale }
            setups[index].name = name
        }
    }
    func dismissMissingApps() { missingBundleIDs = [] }
    /// Display name for an app the user is asked to open; shown in the organizer only, never logged.
    func appDisplayName(bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
    func deleteSetup(id: String) { changeSetups("deleteSetup") { _, setups in setups.removeAll { $0.id == id } } }
    func openApp(bundleID: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            message = "No se encontró la app"; return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            if error != nil { DispatchQueue.main.async { self?.message = "No se pudo abrir la app" } }
        }
    }
    func undoOrganization() { perform("undo") { try $0.undo() } }
    func createSpace(near: String? = nil, moving: WindowIdentity? = nil, displayID: String? = nil) {
        let sourceDisplay = near.flatMap { id in
            desktop?.displays.first { display in boardSpaces(display).contains { $0.id == id } }?.id
        }
        let display = displayID ?? sourceDisplay ?? targetDisplay()
        perform("createSpace", cells: near.map { [$0] } ?? [], display: display, window: moving) { engine in
            _ = try engine.createSpace(nearID: near, displayID: display, moving: moving)
        }
    }
    func createSpaceAt(row: Int, column: Int, moving: WindowIdentity? = nil, displayID: String?) {
        perform("createSpaceAt", display: displayID, window: moving) { _ = try $0.createSpace(nearID:nil,displayID:displayID,row:row,column:column,moving:moving) }
    }
    var displayBoards: DisplayBoards? {
        if let cachedBoards { return cachedBoards }
        guard let desktop, let map = state.dynamicMap else { return nil }
        let boards = DisplayBoards(map: map, configuration: configuration, desktop: desktop)
        cachedBoards = boards
        return boards
    }
    var projectedSpaces: [Space] { displayBoards?.spaces ?? [] }
    func boardSpaces(_ display: Display) -> [Space] {
        (gestureSelection?.boards ?? displayBoards)?.spaces(on: display) ?? []
    }
    func displayName(_ space: Space) -> String {
        space.automaticName == false ? space.name : SpaceLabels.title(windows: windows(in: space))
    }
    func layout(_ space: Space) -> LayoutSnapshot {
        if let identity = space.nativeWindow { return LayoutSnapshot(boot:identity.boot,tree:.root([LayoutNode(id:identity.id,pid:identity.pid)])) }
        let windows = windows(in:space)
        let saved = state.dynamicMap?.layouts[space.id].flatMap { try? LayoutSnapshot(json:$0) }
            ?? LayoutSnapshot(boot:windows.first?.boot ?? "",tree:.root([]))
        return saved.presenting(windows:windows)
    }
    func setSpaceRect(_ id: String, _ rect: SpaceRect, displayID:String? = nil) { perform("setSpaceRect", cells: [id], display: displayID) { try $0.setSpaceRect(id,rect:rect,displayID:displayID) } }
    func beginDrag(window: WindowIdentity? = nil, space: String? = nil) {
        organizingDrag = true; draggedWindow = window; draggedSpace = space
    }
    func endDrag() { organizingDrag = false; draggedWindow = nil; draggedSpace = nil }
    func placeWindow(_ identity: WindowIdentity,in space: String,group: Set<UInt32>,placement: GridCore.WindowPlacement) {
        guard let target = spaces.first(where: { $0.id == space }), let source = desktop?.windows?.first(where: { $0.identity == identity }) else { return }
        let expected = layout(target).tree
        perform("placeWindow", cells: [space], window: identity) { try $0.placeWindow(identity,in:space,group:group,placement:placement,expectedTarget:expected,expectedSourceWorkspace:source.workspace) }
    }
    func placementPreview(_ identity: WindowIdentity,in space: String,group: Set<UInt32>,placement: GridCore.WindowPlacement) -> LayoutSnapshot? {
        guard let source = spaces.first(where: { windows(in:$0).contains(where: { $0.identity == identity }) }), let target = spaces.first(where: { $0.id == space }) else { return nil }
        func find(_ node: LayoutNode) -> LayoutNode? {
            if node.id == identity.id && node.pid == identity.pid { return node }
            return (node.children ?? []).compactMap(find).first
        }
        guard let incoming = find(layout(source).tree) else { return nil }
        return try? layout(target).placing(incoming,beside:group,placement:placement)
    }
    func moveSpaceToVacancy(_ id: String) {
        perform("moveSpaceToVacancy", cells: [id]) { engine in
            guard let anchor = engine.map.spaces.first(where: { $0.id == id }) else { throw GridError.stale }
            let position = engine.map.vacant(near: anchor)
            try engine.moveSpace(id, row: position.row, column: position.column)
        }
    }
    func moveSpaceAt(_ id: String, row: Int, column: Int) { perform("moveSpaceAt", cells: [id]) { try $0.moveSpace(id, row: row, column: column) } }
    func focusWindow(_ identity: WindowIdentity) { perform("focusWindow", window: identity) { try $0.focusWindow(identity) } }
    func restoreOverviewFocus() {
        guard let id = overviewWindowID, let window = desktop?.windows?.first(where: { $0.id == id }) else { return }
        focusWindow(window.identity)
    }
    private func scheduleNavigationHUD() {
        guard navigationPanels.isEmpty, !hudScheduled else { return }
        hudScheduled = true
        let generation = hudGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.hudGeneration == generation else { return }
            self.hudScheduled = false
            guard self.gestureSelection != nil else { return }
            self.showNavigationHUD()
        }
    }
    private func showNavigationHUD() {
        guard navigationPanels.isEmpty else { return }
        hud?.close()
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { continue }
            let id = CFUUIDCreateString(nil,uuid) as String
            guard let display = desktop?.displays.first(where: { $0.id == id }),
                  gestureSelection?.selected[id] != nil else { continue }
            let contentSize = MapPresentation.panelSize(displays:[display],model:self,editable:false)
            let width = min(contentSize.width,screen.visibleFrame.width-48)
            let height = min(contentSize.height,screen.visibleFrame.height-80)
            let panel = NSPanel(contentRect:NSRect(x:screen.visibleFrame.midX-width/2,y:screen.visibleFrame.maxY-height-12,width:width,height:height),styleMask:[.nonactivatingPanel,.borderless],backing:.buffered,defer:false)
            panel.title = "AeroGrid · Navegación"
            panel.level = .floating; panel.isOpaque = false; panel.backgroundColor = .clear; panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
            panel.contentView = NSHostingView(rootView:SpatialHUDView(model:self,display:display))
            panel.orderFrontRegardless(); navigationPanels.append(panel)

        }
    }
    private func closeNavigationHUD() {
        hudGeneration += 1; hudScheduled = false
        navigationPanels.forEach { $0.close() }; navigationPanels.removeAll()
    }
    private func showHUD(_ text: String) {
        hud?.close(); closeNavigationHUD()
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let screen else { return }
        let panel = NSPanel(contentRect: NSRect(x: screen.visibleFrame.midX - 280, y: screen.visibleFrame.maxY - 135, width: 560, height: 108), styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.level = .floating; panel.isOpaque = false; panel.backgroundColor = .clear; panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: Text(text).font(.headline).lineLimit(4).padding(12).frame(maxWidth: .infinity).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12)))
        panel.orderFrontRegardless(); hud = panel
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { [weak panel] in panel?.close() }
    }
    private func writeHealth() {
        guard !isPreview else { return }
        let health = HealthStatus(backendReady: backendReady, gestureInputReady: inputReady,
            accessibilityGranted: AXIsProcessTrusted(), paused: paused, pauseChanging: pauseChanging,
            managementEnabled: backendReady && !pauseChanging ? !paused : nil,
            reconciliationGate: gate.reason ?? "open")
        if health != lastHealth {
            lastHealth = health
            healthFileCurrent = false
            diagnostics.event("health", health)
        }
        guard !healthFileCurrent else { return }
        var status = health
        status.updatedAt = ISO8601DateFormatter().string(from: .now)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(status).write(to: directory.appendingPathComponent("health.json"), options: .atomic)
            healthFileCurrent = true
        } catch {
            diagnostics.event("health-write", ["outcome": "failed"], repeating: "health-write-failed")
        }
    }
}

private struct HealthStatus: Encodable, Equatable {
    let backendReady: Bool
    let gestureInputReady: Bool
    let accessibilityGranted: Bool
    let paused: Bool
    let pauseChanging: Bool
    let managementEnabled: Bool?
    let reconciliationGate: String
    var updatedAt: String?
}

enum ReconciliationDecision { case wait, refresh, recover }

final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool
    init(_ value: Bool) { stored = value }
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

func reconciliationDecision(open: Bool, reopened: Bool) -> ReconciliationDecision {
    guard open else { return .wait }
    return reopened ? .recover : .refresh
}
