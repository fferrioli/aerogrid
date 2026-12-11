import GridCore

enum SettingsPage: String, CaseIterable {
    case general, spaces, gestures, advanced

    var title: String {
        switch self {
        case .general: "General"
        case .spaces: "Espacios"
        case .gestures: "Gestos"
        case .advanced: "Avanzado"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .spaces: "rectangle.3.group"
        case .gestures: "hand.draw"
        case .advanced: "slider.horizontal.3"
        }
    }
}

enum GestureOptions {
    static let actions = ["navigate", "overview", "next-window", "previous-window", "next-grid", "previous-grid"]
    static func name(_ action: String) -> String {
        switch action {
        case "navigate": "Navegar"
        case "overview": "Abrir mapa"
        case "next-window": "Ventana siguiente"
        case "previous-window": "Ventana anterior"
        case "next-grid": "Mapa siguiente"
        case "previous-grid": "Mapa anterior"
        default: "Sin asignar"
        }
    }

    static func modifier(_ mask: Int) -> String {
        let symbols = [(2,"⌃"), (4,"⌥"), (1,"⇧"), (8,"⌘")]
        return mask == 0 ? "Sin tecla" : symbols.filter { mask & $0.0 != 0 }.map(\.1).joined()
    }

    static func direction(_ direction: Direction) -> String {
        switch direction {
        case .up: "↑ Arriba"
        case .down: "↓ Abajo"
        case .left: "← Izquierda"
        case .right: "→ Derecha"
        }
    }

    static func available(in bindings: [GestureBinding]) -> GestureBinding? {
        let used = Set(bindings.map(\.id))
        for mask in [4, 0, 1, 2, 8] + (0...15).filter({ $0.nonzeroBitCount > 1 }) {
            for fingers in [4, 3] {
                for direction in Direction.allCases {
                    let option = GestureBinding(fingers: fingers, modifiers: mask, direction: direction, action: "overview")
                    if !used.contains(option.id) { return option }
                }
            }
        }
        return nil
    }

    static func issue(_ draft: Configuration) -> String? {
        var seen = Set<String>()
        for binding in draft.bindings where !seen.insert(binding.id).inserted {
            return "Gesto repetido · \(binding.fingers) dedos · \(modifier(binding.modifiers)) · \(direction(binding.direction))"
        }
        let displays = draft.displayAssignments.values
        if Set(displays).count != displays.count { return "Cada pantalla se puede asignar una sola vez." }
        do { try draft.validate(); return nil } catch { return error.localizedDescription }
    }
}

enum OverviewPreferences {
    static let hover = "overview.openOnHover"
    static let delay = "overview.hoverDelay"
    static let defaultDelay = 0.55
}
