import AppKit
import SwiftUI
import GridCore
import ScreenCaptureKit

/// The screenshot smoke test and synthetic renderers never start gesture input or modify user state.
@MainActor enum OrganizerPreview {
    /// Installed-app smoke test. Only the disposable panel created here is
    /// eligible, even if the caller already has access to other windows.
    static func verifyCapture() throws {
        guard CGPreflightScreenCaptureAccess() else {
            print("SKIP: Screen Recording access unavailable in this process")
            return
        }
        NSApplication.shared.setActivationPolicy(.accessory)
        let panel = NSPanel(contentRect: NSRect(x: 24, y: 24, width: 240, height: 120),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = NSColor(srgbRed: 0.12, green: 0.68, blue: 0.87, alpha: 1)
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()
        defer { panel.close() }
        let id = CGWindowID(panel.windowNumber)
        let pid = ProcessInfo.processInfo.processIdentifier
        var success: Bool?
        let task = Task { @MainActor in
            defer { if success == nil { success = false } }
            // Give WindowServer a chance to publish the new panel before enumeration.
            try await Task.sleep(for: .milliseconds(180))
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            guard let window = content.windows.first(where: { $0.windowID == id && $0.owningApplication?.processID == pid }),
                  !Task.isCancelled, let image = try await WindowCapture.image(window, limit: 240) else { return }
            guard image.width == 240, image.height == 120,
                  let color = NSBitmapImageRep(cgImage: image).colorAt(x: 120, y: 60)?.usingColorSpace(.sRGB) else { return }
            success = color.greenComponent > color.redComponent + 0.2 && color.blueComponent > color.greenComponent + 0.05
        }
        defer { task.cancel() }
        let deadline = Date().addingTimeInterval(5)
        while success == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.025)) }
        guard success == true else { throw GridError.invalid("Failed to capture the disposable preview panel") }
        print("PASS: ScreenCaptureKit captured the disposable panel at 240 × 120")
    }

    static func render(to url: URL, merge: Bool = false, search: Bool = false, thumbnails: Bool = false) throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let config = Configuration(backendPath: "/usr/bin/false")
        let display = Display(id: "preview", monitor: 1, name: "MacBook", builtin: true, width: 1710, height: 1073)
        var desktop = Desktop(displays: [display], visible: [1: config.grids[0].cells[4].workspace], focusedMonitor: 1)
        desktop.windows = [
            WindowInfo(id: 1, workspace: config.grids[0].cells[4].workspace, title: "AeroGrid — implementación del organizador", appName: "Editor"),
            WindowInfo(id: 2, workspace: config.grids[0].cells[4].workspace, title: "Una ventana con un título largo para verificar que se mantiene legible", appName: "Terminal"),
            WindowInfo(id: 3, workspace: config.grids[0].cells[3].workspace, title: "Conversaciones", appName: "Mensajes"),
            WindowInfo(id: 4, workspace: config.grids[1].cells[6].workspace, title: "Investigación", appName: "Navegador")
        ]
        // Match legacy workspace names so the preview uses exactly the same data path as the app.
        let model = try merge ? AppModel(preview:desktop,previewConfiguration:config) : OrganizerSandbox.model()
        defer { try? FileManager.default.removeItem(at: model.directory) }
        model.showSettings = {}
        // Exercise the real presentation pipeline with an in-memory, fictional
        // settings window. Offline renders must never ask for screen access.
        let suite = "AeroGrid.Render.\(UUID())"
        defer { if thumbnails { UserDefaults.standard.removePersistentDomain(forName: suite) } }
        if thumbnails {
            let sample = try bitmap(AnyView(SettingsView(model: model, page: .spaces)), size: CGSize(width: 900, height: 640))
            guard let image = sample.cgImage else { throw GridError.invalid("No sample image") }
            model.previewSource = { { _, _ in image } }
            model.previewPreferences = PreviewPreferences(defaults: UserDefaults(suiteName: suite), access: { true })
            model.previewPreferences.setEnabled(true)
        }
        let content: AnyView
        if merge {
            let source = model.spaces.first { $0.workspace == config.grids[0].cells[4].workspace }!
            let target = model.spaces.first { $0.workspace == config.grids[0].cells[3].workspace }!
            let moving = model.windows(in: source), existing = model.windows(in: target)
            let sourceLayout = LayoutSnapshot(boot: "test", tree: .root(moving.enumerated().map { index, window in LayoutNode(id: window.id, pid: window.pid, weight: index == 0 ? 2 : 1) }))
            let targetLayout = LayoutSnapshot(boot: "test", tree: .root(existing.map { LayoutNode(id: $0.id, pid: $0.pid) }))
            let result = try targetLayout.merging(sourceLayout, sourceOwners: Set(moving.map(\.identity)), targetOwners: Set(existing.map(\.identity)), focus: moving.first?.id)
            let preview = MergePreview(sourceID: source.id, targetID: target.id, sourceName: "Desarrollo", targetName: "Chat", sourceWindows: moving, targetWindows: existing, sourceLayout: sourceLayout, targetLayout: targetLayout, result: result)
            content = AnyView(MergePreviewView(model: model, preview: preview))
        } else {
            var empty = Space(name: "Vacío", row: 2, column: 0, workspace: "preview-empty", preferredRole: "external")
            empty.userCreated = true
            model.state.dynamicMap?.spaces.append(empty)
            if search { model.beginSearch() }
            content = AnyView(OverviewView(model:model))
        }
        let size: CGSize
        if search { size = thumbnails ? MapPresentation.searchWithPreview : MapPresentation.searchSize }
        else if merge { size = CGSize(width: 620, height: 560) }
        else { size = MapPresentation.panelSize(displays: Array((model.desktop?.displays ?? []).prefix(1)), model: model, editable: true) }
        try render(content, size: size, to: url)
    }

    static func renderSettings(page: SettingsPage, to url: URL) throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let model = try OrganizerSandbox.model()
        defer { try? FileManager.default.removeItem(at: model.directory) }
        model.inputReady = true
        model.message = "2 pantallas conectadas"
        try render(AnyView(SettingsView(model: model, page: page)), size: CGSize(width: 900, height: 640), to: url)
    }

    private static func render(_ content: AnyView, size: CGSize, to url: URL) throws {
        let bitmap = try bitmap(content, size: size)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw GridError.unavailable("Cannot encode organizer preview") }
        try data.write(to: url, options: .atomic)
    }

    private static func bitmap(_ content: AnyView, size: CGSize) throws -> NSBitmapImageRep {
        let view = NSHostingView(rootView: content)
        let window = NSWindow(contentRect: NSRect(origin:.zero,size:size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        view.frame = NSRect(origin:.zero,size:size)
        view.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw GridError.unavailable("Cannot render organizer") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }
}
