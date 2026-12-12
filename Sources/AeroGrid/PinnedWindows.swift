import AppKit
import VideoToolbox
import GridCore
import ScreenCaptureKit

/// A raise request can leave a background app below the key window. Mirror
/// only an obscured pin and hand control back to the original when the user points to it.
@MainActor final class PinnedWindows {
    private var layers: [WindowIdentity: PinLayer] = [:]
    private var failed = Set<WindowIdentity>()
    private var nextCheck: TimeInterval = 0
    var visibleCount: Int { layers.values.filter { $0.panel.isVisible }.count }

    func stop() {
        for layer in layers.values { layer.stop() }
        layers.removeAll()
        failed.removeAll()
    }

    func update(model: AppModel) {
        guard model.sessionReady, !model.paused, !model.pauseChanging, model.backendReady,
              !model.overviewVisible, model.gestureSelection == nil, let desktop = model.desktop else {
            if !layers.isEmpty { stop() }
            return
        }
        let pins = (desktop.windows ?? []).filter { window in
            guard window.mode == .pinned, window.canChangeMode,
                  let monitor = desktop.visible.first(where: { $0.value == window.workspace })?.key else { return false }
            return desktop.nativeVisible?[monitor] == nil
        }
        reconcile(pins, activate: { [weak self, weak model] window, done in
            guard let model, let surface = self?.layers[window.identity]?.surface else { done(false); return }
            model.activatePin(window, current: surface.current, completion: done)
        }, unpin: { [weak model] in model?.setWindowMode(.floating, for: $0) },
           failure: { [weak model] in model?.reportPinFailure() })
    }

    func reconcile(_ pins: [WindowInfo], activate: @escaping (WindowInfo, @escaping (Bool) -> Void) -> Void,
                   unpin: @escaping (WindowInfo) -> Void, failure: @escaping () -> Void) {
        guard !pins.isEmpty else {
            if !layers.isEmpty || !failed.isEmpty { stop() }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= nextCheck else { return }
        nextCheck = now + 0.18
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if front == ProcessInfo.processInfo.processIdentifier { stop(); return }
        let candidates = pins.filter { $0.pid != front && $0.pid != ProcessInfo.processInfo.processIdentifier }
        let rows = candidates.isEmpty ? [] : CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                                         kCGNullWindowID) as? [[String: Any]] ?? []
        let targets = Self.covered(candidates, rows: rows, screenHeight: NSScreen.screens.first?.frame.maxY ?? 0)
        failed.formIntersection(pins.map(\.identity))
        for id in Array(layers.keys) where targets[id] == nil {
            if layers[id]?.surface.handingOff == true, pins.contains(where: { $0.identity == id }) { continue }
            layers.removeValue(forKey: id)?.stop()
        }
        for window in candidates {
            let id = window.identity
            guard let rect = targets[id], !failed.contains(id) else { continue }
            if let layer = layers[id], layer.workspace == window.workspace, layer.panel.frame.size == rect.size {
                if layer.panel.frame.origin != rect.origin { layer.panel.setFrameOrigin(rect.origin) }
                continue
            }
            layers.removeValue(forKey: id)?.stop()
            guard CGPreflightScreenCaptureAccess() else { failed.insert(id); failure(); continue }
            let layer = PinLayer(rect: rect, window: window)
            let dismiss = { [weak self, weak layer] in
                guard let self, let layer, self.layers[id] === layer else { return }
                self.layers.removeValue(forKey: id)?.stop()
            }
            layer.surface.activate = { [weak layer] in
                activate(window) { [weak layer] success in
                    layer?.surface.finishHandoff(success: success, dismiss: dismiss)
                }
            }
            layer.surface.unpin = { dismiss(); unpin(window) }
            layers[id] = layer
            layer.start(for: id) { [weak self, weak layer] in
                guard let self, let layer, self.layers[id] === layer else { return }
                self.layers.removeValue(forKey: id)?.stop()
                self.failed.insert(id)
                failure()
            }
        }
    }

    /// WindowServer returns front-to-back coordinates from the upper left of
    /// the primary display. Ignore menus, the Dock and offscreen parking strips.
    static func covered(_ windows: [WindowInfo], rows: [[String: Any]], screenHeight: CGFloat) -> [WindowIdentity: CGRect] {
        var above: [CGRect] = []
        var result: [WindowIdentity: CGRect] = [:]
        for row in rows {
            guard row["kCGWindowLayer"] as? Int == 0, let id = row["kCGWindowNumber"] as? UInt32,
                  let pid = row["kCGWindowOwnerPID"] as? Int32, pid != ProcessInfo.processInfo.processIdentifier,
                  let bounds = row["kCGWindowBounds"] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds), rect.width > 1, rect.height > 1 else { continue }
            let frame = CGRect(x: rect.minX, y: screenHeight - rect.maxY, width: rect.width, height: rect.height)
            if let window = windows.first(where: { $0.id == id && $0.pid == pid }),
               above.contains(where: { $0.intersects(frame) }),
               NSScreen.screens.contains(where: {
                   let visible = $0.frame.intersection(frame)
                   return visible.width > 16 && visible.height > 16
               }) {
                result[window.identity] = frame
            }
            above.append(frame)
        }
        return result
    }
}

@MainActor private final class PinLayer: NSObject, SCStreamOutput, SCStreamDelegate {
    let panel: NSPanel
    let workspace: String
    let surface: PinSurface
    private var capture: SCStream?
    private var startTask: Task<Void, Never>?
    private var onFailure: (() -> Void)?

    init(rect: CGRect, window: WindowInfo) {
        workspace = window.workspace
        surface = PinSurface(size: rect.size, owner: window.identity)
        panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.colorSpace = .displayP3
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.transient, .ignoresCycle]
        panel.acceptsMouseMovedEvents = true
        surface.setAccessibilityLabel("Activar \(window.appName)")
        surface.wantsLayer = true
        surface.layer?.contentsGravity = .resize
        panel.contentView = surface
    }

    func start(for identity: WindowIdentity, failure: @escaping () -> Void) {
        onFailure = failure
        startTask = Task { [weak self] in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                guard let self, !Task.isCancelled else { return }
                guard let window = content.windows.first(where: {
                    WindowCapture.matches(identity, id: $0.windowID, pid: $0.owningApplication?.processID)
                }) else { failure(); return }
                let filter = SCContentFilter(desktopIndependentWindow: window)
                let scale = CGFloat(filter.pointPixelScale)
                let frame = self.panel.frame
                guard scale.isFinite, scale > 0 else { failure(); return }
                let limit = Int(min(3072, max(frame.width, frame.height) * scale).rounded())
                guard let size = WindowCapture.pixelSize(frame.size, limit: limit) else { failure(); return }
                let config = SCStreamConfiguration()
                config.width = Int(size.width)
                config.height = Int(size.height)
                config.scalesToFit = true
                config.ignoreGlobalClipSingleWindow = true
                config.shouldBeOpaque = false
                config.colorSpaceName = CGColorSpace.displayP3
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.queueDepth = 3
                config.minimumFrameInterval = CMTime(value: 1, timescale: 15)
                config.showsCursor = false
                config.capturesAudio = false
                config.ignoreShadowsSingleWindow = true
                let stream = SCStream(filter: filter, configuration: config, delegate: self)
                try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
                self.capture = stream
                try await stream.startCapture()
                if Task.isCancelled { try? await stream.stopCapture(); return }
                try await Task.sleep(for: .seconds(3))
                if !self.panel.isVisible { failure() }
            } catch { if !Task.isCancelled { failure() } }
        }
    }

    func stop() {
        startTask?.cancel()
        startTask = nil
        onFailure = nil
        panel.orderOut(nil)
        surface.stop()
        surface.layer?.contents = nil
        if let stream = capture {
            capture = nil
            try? stream.removeStreamOutput(self, type: .screen)
            stream.stopCapture(completionHandler: nil)
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor [weak self] in self?.onFailure?() }
    }

    nonisolated func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid, let pixels = sampleBuffer.imageBuffer,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = attachments.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue else { return }
        MainActor.assumeIsolated {
            guard self.capture === stream else { return }
            var image: CGImage?
            guard VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &image) == noErr, let image else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            surface.layer?.contents = image
            CATransaction.commit()
            if !panel.isVisible { panel.orderFrontRegardless() }
        }
    }
}
