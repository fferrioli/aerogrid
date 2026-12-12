import AppKit
import GridCore

/// An obscured window stays passive until the user moves onto it and pauses.
/// Merely showing the panel under a stationary pointer must not change focus.
final class PinSurface: NSView {
    let current = LockedFlag(true)
    var activate: (() -> Void)?
    var unpin: (() -> Void)?
    private let owner: WindowIdentity
    private var dwell: Task<Void, Never>?
    private var fromHover = false
    private var down: CGPoint?
    private var press: PinPress?
    private(set) var handingOff = false

    init(size: CGSize, owner: WindowIdentity) {
        self.owner = owner
        super.init(frame: CGRect(origin: .zero, size: size))
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { nil }

    func stop() {
        current.value = false
        dwell?.cancel()
        activate = nil
        unpin = nil
        press = nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseMoved(with event: NSEvent) {
        dwell?.cancel()
        guard !handingOff, down == nil, event.deltaX != 0 || event.deltaY != 0 else { return }
        dwell = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(95)) } catch { return }
            guard let self, let window = self.window, window.isVisible, self.down == nil,
                  NSEvent.pressedMouseButtons == 0,
                  NSEvent.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) > 0.6,
                  window.frame.contains(NSEvent.mouseLocation),
                  NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber else { return }
            self.fromHover = true
            self.beginHandoff()
        }
    }

    override func mouseExited(with event: NSEvent) {
        dwell?.cancel()
        if fromHover && down == nil && press == nil { current.value = false }
    }
    override func scrollWheel(with event: NSEvent) {
        if event.momentumPhase.isEmpty { beginHandoff() }
    }
    override func mouseDown(with event: NSEvent) {
        dwell?.cancel()
        fromHover = false
        down = event.locationInWindow
    }
    override func mouseDragged(with event: NSEvent) {
        guard let down, !Self.near(down, event.locationInWindow) else { return }
        self.down = nil
        beginHandoff()
    }
    override func mouseUp(with event: NSEvent) {
        guard let down, let window else { return }
        self.down = nil
        guard bounds.contains(event.locationInWindow) else { return }
        if event.clickCount == 1, Self.near(down, event.locationInWindow),
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            press = PinPress(owner: owner, point: window.convertPoint(toScreen: event.locationInWindow))
        }
        beginHandoff()
    }

    private static func near(_ a: CGPoint, _ b: CGPoint) -> Bool { hypot(a.x - b.x, a.y - b.y) <= 4 }

    private func beginHandoff() {
        dwell?.cancel()
        guard !handingOff, current.value else { return }
        handingOff = true
        activate?()
    }

    /// Keep the image in place during the backend focus transaction. A click
    /// arriving during that transition belongs to this surface until mouse-up.
    func finishHandoff(success: Bool, dismiss: @escaping () -> Void) {
        guard success else { dismiss(); return }
        Task { [weak self] in
            for _ in 0..<15 {
                guard let self, self.activate != nil else { return }
                if self.down == nil && NSWorkspace.shared.frontmostApplication?.processIdentifier == self.owner.pid { break }
                try? await Task.sleep(for: .milliseconds(16))
            }
            guard let self, self.activate != nil else { return }
            let action = self.press
            dismiss()
            guard let action else { return }
            await action.performIfCurrent()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        dwell?.cancel()
        let menu = NSMenu()
        let item = menu.addItem(withTitle: "Dejar de fijar", action: #selector(removePin), keyEquivalent: "")
        item.target = self
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
    @objc private func removePin() { unpin?() }
}

/// A quick click can precede the hover handoff. Preserve only the exact native
/// control the user released on. Never replay a pointer event into the desktop.
@MainActor private struct PinPress {
    let owner: WindowIdentity
    let point: CGPoint
    let element: AXUIElement
    let deadline: TimeInterval

    init?(owner: WindowIdentity, point: CGPoint) {
        guard let element = Self.control(at: point, owner: owner) else { return nil }
        self.owner = owner
        self.point = point
        self.element = element
        deadline = ProcessInfo.processInfo.systemUptime + 0.45
    }

    private static func control(at point: CGPoint, owner: WindowIdentity) -> AXUIElement? {
        guard let height = NSScreen.screens.first?.frame.maxY else { return nil }
        let app = AXUIElementCreateApplication(owner.pid)
        AXUIElementSetMessagingTimeout(app, 0.06)
        var target: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(height - point.y), &target) == .success,
              let target else { return nil }
        AXUIElementSetMessagingTimeout(target, 0.06)
        var pid: pid_t = 0
        var role: CFTypeRef?
        guard AXUIElementGetPid(target, &pid) == .success, pid == owner.pid,
              AXUIElementCopyAttributeValue(target, kAXRoleAttribute as CFString, &role) == .success,
              let role = role as? String, [kAXButtonRole, kAXCheckBoxRole, kAXRadioButtonRole].contains(role) else { return nil }
        return target
    }

    func performIfCurrent() async {
        // WindowServer can still report the departing panel for one more frame.
        for _ in 0..<8 {
            if NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == Int(owner.id) { break }
            try? await Task.sleep(for: .milliseconds(16))
        }
        guard ProcessInfo.processInfo.systemUptime < deadline,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == owner.pid,
              NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == Int(owner.id),
              let current = Self.control(at: point, owner: owner), CFEqual(element, current),
              ProcessInfo.processInfo.systemUptime < deadline,
              NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == Int(owner.id) else { return }
        // A slow control may act even on a timeout. Never retry a press.
        AXUIElementPerformAction(current, kAXPressAction as CFString)
    }
}
