import SwiftUI
import Combine
import GridCore

@MainActor final class ApplicationDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    var model: AppModel?
    private var overview: NSWindow?
    private var overviewScreen: NSScreen?
    private var settings: NSWindow?
    private var status: NSStatusItem?
    private var accessTimer: Timer?
    private let pins = PinnedWindows()
    private var pendingOverview: UUID?
    private var openedByHover = false
    private var hoverStarted: Date?
    private var hoverScreen: UInt32?
    private var lastOpened = Date.distantPast
    private var departedAt: Date?
    private var menuDepth = 0
    private var monitors: [Any] = []
    private var menuObservers: [NSObjectProtocol] = []
    private var quitting = false
    private var fixtureHandoff: URL?
    private var statusObservation: AnyCancellable?
    private var updateObservation: AnyCancellable?
    var updates: AppUpdates?
    private var actionsMenu: NSMenu?
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        do {
            let model = try AppModel(); self.model = model
            let updates = AppUpdates(directory: model.directory); self.updates = updates
            updates.onReadyToInstall = { [weak self] in self?.finishPreparedUpdate() }
            model.showSettings = { [weak self] in self?.openSettings() }
            model.showOverview = { [weak self] in self?.openOverview() }
            model.closeOverview = { [weak self] restore in self?.closeOverview(restoreFocus: restore) }
            model.resizeOverview = { [weak self] size in self?.resizeOverview(to:size) }
            status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            status?.button?.image = NSImage(systemSymbolName: "square.grid.3x3", accessibilityDescription: "AeroGrid")
            status?.button?.imagePosition = .imageLeading
            statusObservation = model.$paused.combineLatest(model.$pauseChanging, model.$backendReady, model.$inputReady)
                .combineLatest(model.$testingGestures)
                .receive(on: DispatchQueue.main).sink { [weak self] _ in
                    self?.refreshStatusButton()
                    self?.refreshActionsMenu()
                }
            updateObservation = updates.$phase.combineLatest(updates.$candidate).sink { [weak self] _, _ in
                DispatchQueue.main.async { self?.refreshStatusButton(); self?.refreshActionsMenu() }
            }
            status?.button?.target = self
            status?.button?.action = #selector(statusClicked)
            status?.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
            accessTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkTopAccess() }
            }
            status?.menu = nil
            menuObservers.append(NotificationCenter.default.addObserver(forName:NSMenu.didBeginTrackingNotification,object:nil,queue:.main) { [weak self] _ in
                MainActor.assumeIsolated { self?.menuDepth += 1; self?.model?.organizationMenuOpen = true }
            })
            menuObservers.append(NotificationCenter.default.addObserver(forName:NSMenu.didEndTrackingNotification,object:nil,queue:.main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.menuDepth = max(0, self.menuDepth - 1); self.model?.organizationMenuOpen = self.menuDepth > 0
                }
            })
            if let local = NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown],handler: { [weak self] event in self?.checkOutsideClick(); return event }) { monitors.append(local) }
            if let global = NSEvent.addGlobalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown],handler: { [weak self] _ in self?.checkOutsideClick() }) { monitors.append(global) }
            menuObservers.append(DistributedNotificationCenter.default().addObserver(forName: FixtureSession.handoff, object: nil, queue: .main) { [weak self] notification in
                MainActor.assumeIsolated { self?.beginFixtureHandoff(token: notification.object as? String) }
            })
            model.start()
            updates.start()
            if !model.inputReady && !model.paused { openSettings() }
            else if !model.paused {
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                    guard let self, !self.quitting, !model.paused, !model.backendReady,
                          self.settings == nil, model.sessionReady else { return }
                    self.openSettings()
                }
            }
        } catch {
            let alert = NSAlert(); alert.messageText = "No se pudo iniciar AeroGrid"; alert.informativeText = error.localizedDescription; alert.runModal(); NSApp.terminate(nil)
        }
    }
    private func beginFixtureHandoff(token: String?) {
        guard let model, model.backendReady, !model.paused, !model.pauseChanging,
              !quitting, !model.settingsDirty, !model.savingSettings, fixtureHandoff == nil, updates?.phase.isBusy == false,
              let run = try? FixtureSession.activeRun(), token == run.lastPathComponent else { return }
        do {
            // Cancellation unlinks the same request. Exactly one side can consume it.
            try FileManager.default.moveItem(at: run.appendingPathComponent("handoff-request"),
                                             to: run.appendingPathComponent("handoff-started"))
        } catch { return }
        fixtureHandoff = run
        RunLoop.main.perform(inModes: [.common]) { NSApp.terminate(nil) }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return true
    }
    @objc func statusClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true || model?.paused == true {
            showActionsMenu()
        } else if overview?.isVisible == true || pendingOverview != nil { closeOverview(restoreFocus: true) }
        else { openOverview() }
    }
    private func showActionsMenu() {
        let menu = makeActionsMenu(); menu.delegate = self; actionsMenu = menu
        if let model, !model.paused, model.backendReady {
            model.readActiveWindow { [weak self, weak menu] window in
                guard let self, let menu, self.actionsMenu === menu,
                      let index = menu.items.firstIndex(where: { $0.tag == 101 }),
                      menu.items[index].submenu?.highlightedItem == nil else { return }
                let item = self.activeWindowMenu(model, window: window)
                item.tag = 101
                menu.removeItem(at: index)
                menu.insertItem(item, at: index)
            }
        }
        // Let the status item place its menu below the menu bar. A manual
        // popup at bounds.maxY can start above the screen and show scroll arrows.
        status?.menu = menu
        status?.button?.performClick(nil)
    }
    func makeActionsMenu() -> NSMenu {
        let menu = NSMenu(); menu.autoenablesItems = false
        func add(_ title: String, _ symbol: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.target = self
            menu.addItem(item)
        }
        let statusRow = NSMenuItem.sectionHeader(title: "AeroGrid")
        statusRow.tag = 100
        menu.addItem(statusRow)
        add("Tus espacios", "rectangle.3.group", #selector(openOverview))
        if let model {
            let focused = model.desktop?.windows?.first { $0.id == model.desktop?.focusedWindow }
            let item = activeWindowMenu(model, window: focused)
            item.tag = 101
            menu.addItem(item)
        }
        add("Deshacer organización", "arrow.uturn.backward", #selector(undoOrganization))
        add("Restaurar lugares", "square.grid.2x2", #selector(restorePlaces))
        if let setups = model?.setups, !setups.isEmpty {
            let submenu = NSMenu()
            for setup in setups {
                let item = NSMenuItem(title: setup.name, action: #selector(applySetupItem(_:)), keyEquivalent: "")
                item.target = self; item.representedObject = setup.id; submenu.addItem(item)
            }
            let parent = NSMenuItem(title: "Aplicar setup", action: nil, keyEquivalent: ""); parent.submenu = submenu
            parent.image = NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: nil)
            parent.isEnabled = model?.paused == false && model?.pauseChanging == false
            menu.addItem(parent)
        }
        add("Ajustes…", "gearshape", #selector(openSettings))
        menu.addItem(.separator())
        add("Pausar AeroGrid", "pause", #selector(togglePause))
        add("Recuperar", "arrow.clockwise", #selector(recover))
        menu.addItem(.separator())
        add("Buscar actualizaciones…", "arrow.triangle.2.circlepath", #selector(updatePrimary))
        add("Buscar actualizaciones…", "magnifyingglass", #selector(checkUpdates))
        add("Cancelar actualización", "xmark.circle", #selector(cancelUpdate))
        add("Detalles de la actualización…", "info.circle", #selector(updateDetails))
        add("Buscar automáticamente", "clock", #selector(toggleAutomaticUpdates))
        menu.addItem(.separator())
        add("Salir de AeroGrid", "power", #selector(quit))
        refreshActionsMenu(menu)
        return menu
    }
    private func refreshActionsMenu(_ supplied: NSMenu? = nil) {
        guard let menu = supplied ?? actionsMenu else { return }
        let active = model?.paused == false && model?.pauseChanging == false
        menu.item(withTag: 100)?.title = "AeroGrid · " + (model?.serviceTitle ?? "Activo")
        for item in menu.items {
            switch item.action {
            case #selector(openOverview), #selector(recover): item.isEnabled = active
            case #selector(restorePlaces):
                item.isEnabled = active && model?.state.dynamicMap?.placeTemplates?.isEmpty == false
            case #selector(undoOrganization):
                item.isEnabled = active && model?.state.dynamicMap?.undo.isEmpty == false
            case #selector(togglePause):
                let paused = model?.paused == true
                item.title = paused ? "Reanudar AeroGrid" : "Pausar AeroGrid"
                item.image = NSImage(systemSymbolName: paused ? "play" : "pause", accessibilityDescription: nil)
                item.isEnabled = model?.pauseChanging != true
            case #selector(updatePrimary):
                item.title = updates?.primaryTitle ?? "Buscar actualizaciones…"
                item.isEnabled = updates?.canInstall == true || [.idle, .failed, .cancelled].contains(updates?.phase ?? .idle)
                item.image = NSImage(systemSymbolName: updates?.canInstall == true ? "arrow.down.circle" : "arrow.triangle.2.circlepath", accessibilityDescription: nil)
            case #selector(checkUpdates):
                item.isHidden = updates?.canInstall != true && updates?.phase != .current && updates?.phase != .complete
                item.isEnabled = updates?.phase.isBusy != true && updates?.phase != .checking
            case #selector(cancelUpdate): item.isHidden = updates?.canCancel != true
            case #selector(updateDetails): item.isHidden = updates?.detail.isEmpty != false
            case #selector(toggleAutomaticUpdates): item.state = updates?.automatic == true ? .on : .off
            default: break
            }
        }
    }
    private func refreshStatusButton() {
        let paused = model?.paused ?? false
        let attention = !paused && (model?.backendReady == false || model?.inputReady == false)
        status?.button?.title = updates?.hasUpdate == true ? "↑" : ""
        status?.button?.image = NSImage(systemSymbolName: paused ? "pause.circle" : attention ? "exclamationmark.triangle" : "square.grid.3x3", accessibilityDescription: "AeroGrid")
        status?.button?.toolTip = updates?.hasUpdate == true ? "AeroGrid · Hay una actualización disponible" : "AeroGrid · \(model?.serviceTitle ?? "") · Clic derecho para ver opciones"
    }
    func menuDidClose(_ menu: NSMenu) {
        if menu === actionsMenu { status?.menu = nil; actionsMenu = nil }
    }
    @objc func updatePrimary() { if updates?.canInstall == true { updates?.install() } else { updates?.check() } }
    @objc func checkUpdates() { updates?.check() }
    @objc func cancelUpdate() { updates?.cancel() }
    func finishPreparedUpdate() {
        guard let updates else { return }
        // The worker polls until handoff. Leave the draft intact and retry on the next ready tick.
        guard model?.settingsDirty != true, model?.savingSettings != true else { return }
        do {
            try updates.handOff()
            // AppKit waits in a nested termination loop. Leave the MainActor callback
            // first so prepareToQuit's main-queue reply can run inside that loop.
            RunLoop.main.perform(inModes: [.common]) { NSApp.terminate(nil) }
        } catch { updates.fail(error.localizedDescription) }
    }
    @objc func updateDetails() { updates?.showDetails() }
    @objc func toggleAutomaticUpdates() {
        updates?.automatic.toggle(); refreshActionsMenu()
        if updates?.automatic == true { updates?.check() }
    }
    @objc func undoOrganization() { model?.undoOrganization() }
    @objc func openOverview() { presentOverview(hover: false) }
    private func presentOverview(hover: Bool) {
        guard let model, model.sessionReady, !model.paused, !model.pauseChanging, overview?.isVisible != true, pendingOverview == nil else { return }
        let request = UUID()
        pendingOverview = request
        lastOpened = Date()
        model.captureWindowForOverview { [weak self] in
            guard let self, self.pendingOverview == request else { return }
            self.pendingOverview = nil
            guard model.sessionReady, !model.paused, !model.pauseChanging, !self.quitting else { return }
            self.openedByHover = hover
            if self.overview == nil {
                let panel = OrganizerPanel(contentRect: NSRect(x: 0, y: 0, width: 760, height: 490), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                panel.organizer = model
                panel.acceptsMouseMovedEvents = true
                panel.title = "AeroGrid · Tus espacios"; panel.level = .floating
                panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
                panel.onCancel = { [weak self] in self?.closeOverview(restoreFocus:true) }
                panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = false
                self.overview = panel
            }
            self.overview?.contentView = NSHostingView(rootView:OverviewView(model:model))
            model.editingOrganization = false
            self.overviewScreen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
            let displays = model.desktop?.displays ?? []
            let active = displays.first { $0.id == model.targetDisplay() } ?? displays.first
            self.resizeOverview(to:MapPresentation.panelSize(displays:active.map { [$0] } ?? [],model:model,editable:true))
            model.overviewVisible = true
            self.overview?.makeKeyAndOrderFront(nil)
        }
    }
    private func resizeOverview(to size:CGSize) {
        guard let overview, let screen = overviewScreen ?? NSScreen.main else { return }
        let width = min(max(300,size.width),screen.visibleFrame.width-32)
        let height = min(max(180,size.height),screen.visibleFrame.height-70)
        let frame = NSRect(x:screen.visibleFrame.midX-width/2,y:screen.visibleFrame.maxY-height-12,width:width,height:height)
        if overview.frame != frame { overview.setFrame(frame,display:true) }
    }
    func closeOverview(restoreFocus: Bool) {
        pendingOverview = nil
        let wasVisible = overview?.isVisible == true
        overview?.orderOut(nil); overview?.contentView = nil
        model?.keyboardSelection = nil
        model?.organizerSearch = nil
        model?.overviewVisible = false; model?.endDrag(); model?.editingOrganization = false; departedAt = nil; lastOpened = Date()
        if restoreFocus && wasVisible { model?.restoreOverviewFocus() }
    }
    private func checkTopAccess() {
        if let model, !quitting { pins.update(model: model) }
        if NSEvent.pressedMouseButtons == 0 && model?.organizingDrag == true { model?.endDrag() }
        if let overview, overview.isVisible {
            guard openedByHover, model?.organizerSearch == nil, model?.organizingDrag != true, model?.editingOrganization != true, menuDepth == 0, NSEvent.pressedMouseButtons == 0 else { departedAt = nil; return }
            if overview.frame.insetBy(dx:-30,dy:-35).contains(NSEvent.mouseLocation) { departedAt = nil }
            else if let departedAt, Date().timeIntervalSince(departedAt) > 0.65 { closeOverview(restoreFocus:true) }
            else if departedAt == nil { departedAt = Date() }
            return
        }
        guard menuDepth == 0, pendingOverview == nil, model?.paused != true, model?.pauseChanging != true, model?.gestureSelection == nil, overview?.isVisible != true, Date().timeIntervalSince(lastOpened) > 1.2,
              NSEvent.pressedMouseButtons == 0, let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) else {
            hoverStarted = nil; return
        }
        let point = NSEvent.mouseLocation
        let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        let inZone = abs(point.x - screen.frame.midX) <= 80 && point.y >= screen.frame.maxY - max(5, screen.safeAreaInsets.top)
        guard inZone, UserDefaults.standard.object(forKey: OverviewPreferences.hover) as? Bool != false else { hoverStarted = nil; return }
        if hoverScreen != id { hoverStarted = nil; hoverScreen = id }
        if hoverStarted == nil { hoverStarted = Date() }
        let delay = UserDefaults.standard.object(forKey: OverviewPreferences.delay) as? Double ?? OverviewPreferences.defaultDelay
        if let start = hoverStarted, Date().timeIntervalSince(start) >= delay { hoverStarted = nil; presentOverview(hover: true) }
    }
    private func checkOutsideClick() {
        // Let the status button handle its own mouse-up toggle.
        if let button = status?.button, let frame = button.window?.convertToScreen(button.convert(button.bounds, to: nil)),
           frame.contains(NSEvent.mouseLocation) { return }
        guard let overview, overview.isVisible, model?.organizingDrag != true, model?.editingOrganization != true,
              menuDepth == 0, !overview.frame.contains(NSEvent.mouseLocation) else { return }
        // An outside click gives focus to the clicked app; don't override it.
        closeOverview(restoreFocus:false)
    }
    @objc func openSettings() {
        guard let model else { return }
        if overview?.isVisible == true || pendingOverview != nil { closeOverview(restoreFocus: false) }
        if settings == nil {
            settings = makeWindow(title: "Ajustes de AeroGrid", view: SettingsView(model: model))
            settings?.delegate = self
        }
        NSApp.activate(ignoringOtherApps: true); settings?.makeKeyAndOrderFront(nil)
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === settings, let model else { return true }
        guard !model.savingSettings else { return false }
        guard model.settingsDirty else { return true }
        let alert = NSAlert()
        alert.messageText = "¿Descartar los cambios sin guardar?"
        alert.informativeText = "Podés seguir editando y guardar con ⌘S."
        alert.addButton(withTitle: "Seguir editando")
        alert.addButton(withTitle: "Descartar cambios")
        return alert.runModal() == .alertSecondButtonReturn
    }
    func windowDidResignKey(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window === settings, model?.testingGestures == true {
            model?.testingGestures = false
        }
    }
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settings else { return }
        model?.settingsDirty = false
        if model?.testingGestures == true { model?.testingGestures = false }
        window.contentView = nil
        settings = nil
    }
    @objc func togglePause() { if let model { model.setPaused(!model.paused) } }
    @objc func recover() { model?.recover() }
    @objc func restorePlaces() { model?.restorePlaces() }
    @objc func applySetupItem(_ sender: NSMenuItem) { if let id = sender.representedObject as? String { model?.applySetup(id: id) } }
    @objc func quit() { NSApp.terminate(nil) }
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        if quitting { return .terminateLater }
        if let settings, !windowShouldClose(settings) { return .terminateCancel }
        updates?.stop()
        guard let model else { return .terminateNow }
        quitting = true
        pins.stop()
        model.prepareToQuit(preservingBackend: fixtureHandoff != nil) {
            if let run = self.fixtureHandoff {
                try? Data().write(to: run.appendingPathComponent("handoff-ready"), options: .atomic)
            }
            sender.reply(toApplicationShouldTerminate:true)
        }
        return .terminateLater
    }
    private func makeWindow<V: View>(title: String, view: V) -> NSWindow {
        let available = NSScreen.main?.visibleFrame.size ?? CGSize(width: 900, height: 700)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: min(900, available.width - 32), height: min(640, available.height - 54)), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = title; window.contentView = NSHostingView(rootView: view); window.isReleasedWhenClosed = false; window.center()
        return window
    }
    func applicationWillTerminate(_ notification: Notification) { updates?.stop(); accessTimer?.invalidate(); model?.stop() }
}

@main
struct AeroGridMain {
    @MainActor static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        let otherInstances = NSRunningApplication.runningApplications(withBundleIdentifier: "local.AeroGrid").filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        if args.first == "--verify-update-termination", args.count == 2 {
            do { try UpdateTerminationVerification.run(output: URL(fileURLWithPath: args[1])) }
            catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
            return
        }
        if args.first == "--benchmark-idle", args.count == 2 {
            do { try IdlePerformanceVerification.run(output: URL(fileURLWithPath: args[1])) }
            catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
            return
        }
        if args.first == "--verify-status-menu", args.count == 2 {
            do { try ApplicationDelegate.verifyStatusMenu(output: URL(fileURLWithPath: args[1])) }
            catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
            return
        }
        if args.first == "--fixture-handoff" {
            do {
                guard args.count == 1 else { throw GridError.invalid("Invalid fixture handoff request") }
                let run = try FixtureSession.activeRun()
                guard let controller = otherInstances.first else { throw GridError.unavailable("Start the installed controller first") }
                DistributedNotificationCenter.default().postNotificationName(FixtureSession.handoff, object: run.lastPathComponent,
                                                                             userInfo: nil, deliverImmediately: true)
                print(controller.processIdentifier)
            } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
            return
        }
        if args.first == "--fixture-observe" {
            do {
                guard args.count == 2 else { throw GridError.invalid("Use scripts/live-diagnostics-smoke.py to observe fixtures") }
                try FixtureSession.observe(token: args[1])
            }
            catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
            return
        }
        if args.first == "--verify-organizer-fixtures" {
            do {
                guard args.count == 2 else { throw GridError.invalid("Use scripts/run-live-smoke.py --organizer") }
                try OrganizerVerification.run(token: args[1])
            } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
            return
        }
        if args.first == "--verify-dynamic-fixtures" {
            do {
                guard args.count == 2 || (args.count == 3 && args[2] == "--normal-only") else {
                    throw GridError.invalid("Use scripts/run-live-smoke.py --dynamic to verify fixtures")
                }
                try DynamicVerification.run(token: args[1], nativeChecks: args.count == 2)
            }
            catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
            return
        }
        if args.first == "--replay-gestures", args.count == 3 {
            do { try GestureReplay.run(input:URL(fileURLWithPath:args[1]),output:URL(fileURLWithPath:args[2])) }
            catch { fputs("\(error.localizedDescription)\n",stderr); exit(1) }
            return
        }
        if args.first == "--verify-panel-lifecycle", args.count == 2 {
            do { try PanelVerification.run(output:URL(fileURLWithPath:args[1])) }
            catch { fputs("\(error.localizedDescription)\n",stderr); exit(1) }
            return
        }
        if args == ["--verify-window-preview"] {
            do { try OrganizerPreview.verifyCapture() }
            catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
            return
        }
        if args.first == "--preview-organizer" {
            do { try OrganizerSandbox.run() } catch { fputs("\(error.localizedDescription)\n",stderr); exit(1) }
            return
        }
        if args.first == "--render-settings" {
            guard args.count == 3, let page = SettingsPage(rawValue: args[1]) else { exit(1) }
            do { try OrganizerPreview.renderSettings(page: page, to: URL(fileURLWithPath: args[2])) }
            catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
            return
        }
        if args.first == "--render-organizer" {
            guard args.count == 2 || (args.count == 3 && ["--merge", "--search", "--thumbnails", "--search-preview"].contains(args[2])) else { fputs("Usage: --render-organizer PATH [--merge|--search|--thumbnails|--search-preview]\n", stderr); exit(1) }
            do { try OrganizerPreview.render(to: URL(fileURLWithPath: args[1]), merge: args.last == "--merge", search: args.last == "--search" || args.last == "--search-preview",
                                          thumbnails: args.last == "--thumbnails" || args.last == "--search-preview") }
            catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
            return
        }
        if args.first == "--validate-spatial-state" {
            do {
                guard args.count == 2 else { throw GridError.invalid("Usage: --validate-spatial-state DIRECTORY") }
                let directory = URL(fileURLWithPath:args[1],isDirectory:true)
                let config = try JSONDecoder().decode(Configuration.self,from:Data(contentsOf:directory.appendingPathComponent("config.json")))
                let saved = try JSONDecoder().decode(RuntimeState.self,from:Data(contentsOf:directory.appendingPathComponent("state.json")))
                let engine = try DynamicEngine(configuration:config,state:saved,backend:AeroSpaceBackend(path:config.backendPath))
                guard engine.map.version == 3 else { throw GridError.invalid("Recover the pending operation before validating migration") }
                let second = try DynamicEngine(configuration:config,state:engine.state,backend:AeroSpaceBackend(path:config.backendPath))
                guard engine.state == second.state else { throw GridError.invalid("Migration is not idempotent") }
                let report:[String:Any] = ["version":engine.map.version,"spaces":engine.map.spaces.count,
                    "idsPreserved":saved.dynamicMap?.spaces.map(\.id) == engine.map.spaces.map(\.id),
                    "workspacesPreserved":saved.dynamicMap?.spaces.map(\.workspace) == engine.map.spaces.map(\.workspace),
                    "idempotent":true,"writesUserState":false]
                print(String(decoding:try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]),as:UTF8.self))
            } catch { fputs("\(error.localizedDescription)\n",stderr); exit(1) }
            return
        }
        if args.first == "--validate-config" {
            do {
                guard args.count == 2 else { throw GridError.invalid("Usage: AeroGrid --validate-config FILE") }
                let data = try Data(contentsOf: URL(fileURLWithPath: args[1]))
                try JSONDecoder().decode(Configuration.self, from: data).validate()
                print("AeroGrid configuration is valid")
            } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
            return
        }
        if args.first == "--action" {
            guard !otherInstances.isEmpty else { fputs("AeroGrid isn't running. Open ~/Applications/AeroGrid.app first.\n", stderr); exit(1) }
            DistributedNotificationCenter.default().postNotificationName(.init("local.AeroGrid.action"), object: nil, userInfo: ["arguments": Array(args.dropFirst())], deliverImmediately: true)
            return
        }
        if args.first == "--migrate-state" {
            do {
                guard otherInstances.isEmpty else { throw GridError.invalid("Quit AeroGrid before migrating its state") }
                let admission = try FixtureSession.admitController()
                defer { withExtendedLifetime(admission) {} }
                let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/AeroGrid")
                let store = try Store(directory: directory)
                guard let config = try store.load(Configuration.self, name: "config.json") else { throw GridError.invalid("Configuration not installed") }
                let saved = try store.load(RuntimeState.self, name: "state.json") ?? RuntimeState()
                let engine = try DynamicEngine(configuration: config, state: saved, backend: AeroSpaceBackend(path: config.backendPath), store: store)
                try engine.importVisibleLayouts()
                print("Dynamic map migrated; current visible layouts preserved")
            } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
            return
        }
        if args.first == "--map" {
            do {
                let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/AeroGrid")
                guard let state = try Store(directory: directory).load(RuntimeState.self, name: "state.json"), let map = state.dynamicMap else { throw GridError.unavailable("Dynamic map not yet migrated") }
                let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                print(String(decoding: try encoder.encode(map), as: UTF8.self))
            } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
            return
        }
        if args.first == "--status" {
            do {
                let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/AeroGrid")
                guard let config = try Store(directory: dir).load(Configuration.self, name: "config.json") else { throw GridError.unavailable("Configuration not installed") }
                let backend = AeroSpaceBackend(path: config.backendPath)
                print(try backend.run(["grid-layout", "status"]))
            } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
            return
        }
        if args.first == "--health" {
            let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/AeroGrid/health.json")
            if let data = try? Data(contentsOf: path) { print(String(decoding: data, as: UTF8.self)) }
            else { fputs("AeroGrid hasn't published health yet.\n", stderr); exit(1) }
            return
        }
        if !otherInstances.isEmpty { return }
        do {
            let admission = try FixtureSession.admitController()
            let app = NSApplication.shared
            let delegate = ApplicationDelegate(); app.delegate = delegate
            withExtendedLifetime((admission, delegate)) { app.run() }
        } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
    }
}

final class OrganizerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    weak var organizer: AppModel?
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, attachedSheet == nil, let organizer {
            if organizer.organizerSearch != nil {
                if organizer.handleSearchKey(event) { return }
            } else if !(firstResponder is NSTextView), organizer.handleOrganizerKey(event) { return }
        }
        super.sendEvent(event)
    }
    var onCancel: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

extension ApplicationDelegate {
    /// Uses its own status item and temporary preferences, without starting a
    /// model, touching Accessibility, or stopping the installed AeroGrid.
    static func verifyStatusMenu(output: URL) throws {
        let app = NSApplication.shared; app.setActivationPolicy(.accessory); app.finishLaunching()
        let delegate = ApplicationDelegate()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        delegate.status = item
        item.button?.image = NSImage(systemSymbolName: "square.grid.3x3", accessibilityDescription: "AeroGrid menu verification")
        item.button?.target = delegate; item.button?.action = #selector(statusClicked)
        defer { NSStatusBar.system.removeStatusItem(item) }
        let suite = "AeroGrid.MenuVerification.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set(try JSONEncoder().encode(UpdateCandidate(revision: String(repeating: "b", count: 40), title: "Fixture update")), forKey: "updates.candidate")
        delegate.updates = AppUpdates(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), revision: String(repeating: "a", count: 40), preferences: preferences)
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        var visibleFrames: [NSRect] = []
        var nativeMenuAttached = false
        let timer = Timer(timeInterval: 0.3, repeats: false) { _ in
            MainActor.assumeIsolated {
                nativeMenuAttached = delegate.status?.menu != nil
                visibleFrames = app.windows.filter { $0.isVisible && $0.level.rawValue >= NSWindow.Level.popUpMenu.rawValue }.map(\.frame)
                delegate.status?.menu?.cancelTracking()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        delegate.showActionsMenu()
        timer.invalidate()
        let menu = delegate.makeActionsMenu()
        let report: [String: Any] = [
            "nativeStatusMenuAttached": nativeMenuAttached,
            "menuDetachedOnClose": item.menu == nil,
            "updateActionAvailable": menu.items.contains { $0.title == "Actualizar AeroGrid…" && $0.isEnabled },
            "menuWindowObserved": !visibleFrames.isEmpty,
            "menuWindowFrames": visibleFrames.map(NSStringFromRect),
            "screenFrames": NSScreen.screens.map { NSStringFromRect($0.frame) },
            "menuSize": NSStringFromSize(menu.size),
            "menuFitsVertically": !visibleFrames.isEmpty && visibleFrames.allSatisfy { frame in NSScreen.screens.contains { frame.minY >= $0.frame.minY && frame.maxY <= $0.frame.maxY + 2 } },
            "allRowsVisibleWithoutHover": visibleFrames.contains { $0.height >= menu.size.height },
            "writesUserState": false
        ]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: output, options: .atomic)
        guard nativeMenuAttached, item.menu == nil,
              report["allRowsVisibleWithoutHover"] as? Bool == true,
              report["menuFitsVertically"] as? Bool == true else { throw UpdateError.message("Native status menu placement or lifecycle failed") }
    }
}
