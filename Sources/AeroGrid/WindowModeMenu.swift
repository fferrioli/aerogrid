import AppKit
import SwiftUI
import GridCore

extension WindowMode {
    var symbol: String {
        switch self {
        case .tiled: "rectangle.split.2x1"
        case .floating: "macwindow"
        case .pinned: "pin.fill"
        }
    }
    var hint: String {
        switch self {
        case .tiled: "Comparte el espacio con las otras ventanas."
        case .floating: "Movela y ajustá su tamaño libremente."
        case .pinned: "Si otra app la tapa, mantené el puntero sobre la vista para activar la ventana original."
        }
    }
}

extension WindowInfo {
    var menuName: String {
        guard !title.isEmpty, title != appName else { return appName }
        let short = title.count > 42 ? String(title.prefix(39)) + "…" : title
        return "\(appName) · \(short)"
    }
}

struct WindowModeChoices: View {
    let model: AppModel
    let window: WindowInfo
    var body: some View {
        if window.canChangeMode {
            Picker("Modo de ventana", selection: Binding(get: { window.mode }, set: { model.setWindowMode($0, for: window) })) {
                ForEach(WindowMode.allCases, id: \.self) { option in
                    Label(option.title, systemImage: option.symbol).tag(option).help(option.hint)
                }
            }.pickerStyle(.inline)
        }
    }
}

/// Each native menu retains the exact window from the time it opened. A refresh
/// that reuses a tile for a different owner must never retarget a pending click.
@MainActor final class WindowModeItem: NSMenuItem {
    private weak var model: AppModel?
    private let window: WindowInfo
    private let mode: WindowMode
    private let requireFocus: Bool

    private init(model: AppModel, window: WindowInfo, mode: WindowMode, requireFocus: Bool) {
        self.model = model
        self.window = window
        self.mode = mode
        self.requireFocus = requireFocus
        super.init(title: mode.title, action: #selector(selectMode), keyEquivalent: "")
        target = self
        image = NSImage(systemSymbolName: mode.symbol, accessibilityDescription: nil)
        state = mode == window.mode ? .on : .off
        toolTip = mode.hint
    }
    required init(coder: NSCoder) { fatalError("Programmatic menu item") }
    @objc private func selectMode() { model?.setWindowMode(mode, for: window, requireFocus: requireFocus) }

    static func append(to menu: NSMenu, model: AppModel, window: WindowInfo, requireFocus: Bool = false) {
        guard window.canChangeMode else { return }
        for mode in WindowMode.allCases {
            menu.addItem(WindowModeItem(model: model, window: window, mode: mode, requireFocus: requireFocus))
        }
    }
}

extension ApplicationDelegate {
    func activeWindowMenu(_ model: AppModel, window: WindowInfo?) -> NSMenuItem {
        let parent = NSMenuItem(title: "Ventana activa", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        if let window, window.canChangeMode {
            submenu.addItem(.sectionHeader(title: window.menuName))
            WindowModeItem.append(to: submenu, model: model, window: window, requireFocus: true)
            parent.title = "Ventana · \(window.appName)"
        }
        parent.image = NSImage(systemSymbolName: window?.mode.symbol ?? "macwindow", accessibilityDescription: nil)
        parent.isEnabled = !submenu.items.isEmpty && !model.paused && !model.pauseChanging && model.backendReady
        parent.submenu = submenu
        return parent
    }
}
