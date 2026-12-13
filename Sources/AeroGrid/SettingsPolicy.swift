import GridCore

enum SettingsPage: String, CaseIterable {
    case general, spaces, gestures, advanced, guide

    var title: String {
        switch self {
        case .general: "General"
        case .spaces: "Espacios"
        case .gestures: "Gestos"
        case .advanced: "Avanzado"
        case .guide: "Guía rápida"
        }
    }

    var subtitle: String {
        switch self {
        case .general: "Inicio, permisos y estado de AeroGrid."
        case .spaces: "Personalizá el mapa y elegí qué pantalla controla cada gesto."
        case .gestures: "Elegí una combinación y asigná una acción a cada dirección."
        case .advanced: "Administrá tu configuración y los registros de esta Mac."
        case .guide: "Atajos y formas de organizar las ventanas desde el mapa."
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .spaces: "rectangle.3.group"
        case .gestures: "hand.draw"
        case .advanced: "slider.horizontal.3"
        case .guide: "book.closed"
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
        case "next-grid": "Espacio siguiente"
        case "previous-grid": "Espacio anterior"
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

    static func available(in bindings: [GestureBinding], preferring chord: GestureChord? = nil) -> GestureBinding? {
        let used = Set(bindings.map(\.id))
        let masks = [4, 0, 1, 2, 8] + (0...15).filter { $0.nonzeroBitCount > 1 }
        let tabs = masks.flatMap { [GestureChord(fingers: 4, modifiers: $0), GestureChord(modifiers: $0)] }
        for chord in (chord.map { [$0] } ?? []) + tabs {
            for direction in Direction.allCases {
                let option = GestureBinding(fingers: chord.fingers, modifiers: chord.modifiers, direction: direction, action: "overview")
                if !used.contains(option.id) { return option }
            }
        }
        return nil
    }

    static func issue(_ draft: Configuration) -> String? {
        var seen = Set<String>()
        for binding in draft.bindings where !seen.insert(binding.id).inserted {
            return "Gesto repetido · \(binding.fingers) dedos · \(modifier(binding.modifiers)) · \(direction(binding.direction.mapping(inverted: draft.invert)))"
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
