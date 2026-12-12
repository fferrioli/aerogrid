import GridCore

/// A tab describes what the hand does. Binding directions are the directions
/// the recognizer emits *after* applying inversion.
struct GestureChord: Hashable {
    var fingers: Int
    var modifiers: Int

    init(fingers: Int = 3, modifiers: Int = 0) {
        self.fingers = fingers
        self.modifiers = modifiers
    }

    init(_ binding: GestureBinding) {
        self.init(fingers: binding.fingers, modifiers: binding.modifiers)
    }

    var title: String {
        let keys = modifiers == 0 ? "" : GestureOptions.modifier(modifiers) + "  "
        return "\(keys)\(fingers) dedos"
    }

    static func tabs(for bindings: [GestureBinding]) -> [GestureChord] {
        Set(bindings.map(Self.init)).sorted { ($0.modifiers, $0.fingers) < ($1.modifiers, $1.fingers) }
    }

    func binding(for motion: Direction, inverted: Bool) -> GestureBinding {
        GestureBinding(fingers: fingers, modifiers: modifiers, direction: motion.mapping(inverted: inverted))
    }
}

extension Direction {
    func mapping(inverted: Bool) -> Direction {
        guard inverted else { return self }
        switch self {
        case .left: return .right
        case .right: return .left
        case .up: return .down
        case .down: return .up
        }
    }

    var motionName: String {
        switch self {
        case .left: "Izquierda"
        case .right: "Derecha"
        case .up: "Arriba"
        case .down: "Abajo"
        }
    }

    var movement: String {
        switch self {
        case .left: "a la izquierda"
        case .right: "a la derecha"
        case .up: "hacia arriba"
        case .down: "hacia abajo"
        }
    }
}

struct GestureReading: Equatable {
    let chord: GestureChord
    let motion: Direction
    let displayID: String?

    init(_ swipe: RecognizedSwipe, inverted: Bool) {
        chord = GestureChord(fingers: swipe.fingers, modifiers: swipe.modifiers)
        motion = swipe.direction.mapping(inverted: inverted)
        displayID = swipe.displayID
    }

    func binding(in draft: Configuration) -> GestureBinding? {
        let id = chord.binding(for: motion, inverted: draft.invert).id
        return draft.bindings.first { $0.id == id }
    }
}

extension GestureOptions {
    static func title(for binding: GestureBinding) -> String {
        binding.action == "navigate" ? "Ir \(binding.direction.movement)" : name(binding.action)
    }

    static func detail(for binding: GestureBinding) -> String {
        switch binding.action {
        case "navigate": binding.scope == .all ? "Todas las pantallas" : "Pantalla activa"
        case "previous-grid", "next-grid": "En esta pantalla"
        case "previous-window", "next-window": "En el espacio actual"
        default: "Tus espacios"
        }
    }

    static func restoreGestures(in draft: inout Configuration) {
        let defaults = Configuration(backendPath: draft.backendPath)
        draft.bindings = defaults.bindings
        draft.threshold = defaults.threshold
        draft.skipEmptySpaces = defaults.skipEmptySpaces
        draft.invert = defaults.invert
    }

    /// Only replace the originally edited binding. Never steal another
    /// direction, even if a sheet is still open when the draft changes.
    @discardableResult static func assign(_ new: GestureBinding, replacing original: GestureBinding?,
                                         in bindings: inout [GestureBinding]) -> Bool {
        guard !bindings.contains(where: { $0.id == new.id && $0 != original }) else { return false }
        if let original {
            guard let index = bindings.firstIndex(of: original) else { return false }
            bindings[index] = new
        } else { bindings.append(new) }
        return true
    }
}

struct GestureCommand: Hashable {
    let action: String
    var scope: Scope = .active

    static let options = [GestureCommand(action: "navigate"), GestureCommand(action: "navigate", scope: .all)]
        + GestureOptions.actions.filter { $0 != "navigate" }.map { GestureCommand(action: $0) }

    init(action: String, scope: Scope = .active) {
        self.action = action
        self.scope = scope
    }

    init(_ value: GestureBinding) {
        self.init(action: value.action, scope: value.action == "navigate" ? value.scope : .active)
    }

    func apply(to value: inout GestureBinding) {
        value.action = action
        if action == "navigate" { value.scope = scope }
    }

    func label(direction: Direction) -> String {
        guard action == "navigate" else { return GestureOptions.name(action) }
        return "Ir \(direction.movement) · \(scope == .all ? "Todas las pantallas" : "Pantalla activa")"
    }
}
