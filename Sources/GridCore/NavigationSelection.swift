import Foundation

/// A gesture previews this immutable observation. It never activates intermediate workspaces.
public struct NavigationSelection {
    public let topology: String
    public let originDisplayID: String
    public let origin: [String: NavigationAnchor]
    public private(set) var selected: [String: NavigationAnchor]
    public let boards: DisplayBoards
    public var spaces: [Space] { boards.spaces }
    public let eligible: [String: Set<String>]
    public var owners: [String: Set<WindowIdentity>] { boards.owners }
    public private(set) var atBoundary = false
    private var history: [(direction: Direction, before: [String: NavigationAnchor])] = []
    public init(map: SpaceMap, configuration: Configuration, desktop: Desktop, scope: Scope, displayID: String?) throws {
        let active = try desktop.targetDisplay(id: displayID)
        topology = desktop.topology; originDisplayID = active.id
        let boards = DisplayBoards(map: map, configuration: configuration, desktop: desktop)
        self.boards = boards
        let spaces = boards.spaces
        let displays = scope == .all ? desktop.displays : [active]
        var entries: [String: NavigationAnchor] = [:], allowed: [String: Set<String>] = [:]
        for display in displays {
            guard let current = Self.current(map: map, display: display, desktop: desktop),
                  let projected = spaces.first(where: { $0.id == current.id }) else { throw GridError.boundary }
            var remembered = map.anchors?[display.id]
            if let old = remembered?.frame, remembered?.spaceID == current.id {
                remembered?.x += Double(projected.column-old.column)
                remembered?.y += Double(projected.row-old.row)
                remembered?.frame = projected.rect
            }
            entries[display.id] = remembered?.spaceID == current.id ? remembered : NavigationAnchor(space: projected)
            let candidates = boards.eligible(on: display)
            allowed[display.id] = configuration.skipEmptySpaces == true
                ? candidates.filter { boards.owners[$0]?.isEmpty == false } : candidates
        }
        origin = entries; selected = entries; eligible = allowed
    }
    @discardableResult public mutating func step(_ direction: Direction) -> Bool {
        atBoundary = false
        if let last = history.last, Self.opposite(last.direction) == direction {
            selected = last.before; history.removeLast(); return true
        }
        var candidates: [String: [String]] = [:]
        for display in selected.keys.sorted() {
            guard let entry = selected[display], let source = spaces.first(where: { $0.id == entry.spaceID }) else { return false }
            candidates[display] = SpatialNavigation.candidates(from: source, anchor: entry, direction: direction, spaces: spaces,
                eligible: eligible[display] ?? []).map(\.id)
        }
        guard let destinations = CoordinatedDestinations.resolve(candidates) else { atBoundary = true; return false }
        var next = selected
        for (display, id) in destinations {
            guard let target = spaces.first(where: { $0.id == id }), let entry = selected[display] else { return false }
            next[display] = entry.entering(target, direction: direction)
        }
        history.append((direction, selected)); selected = next
        return true
    }
    /// Use the exact next step, including coordinated moves and backtracking, for the arrows.
    public func neighbors(on displayID: String) -> [Direction: String] {
        var result: [Direction: String] = [:]
        for direction in Direction.allCases {
            var preview = self
            if preview.step(direction) { result[direction] = preview.selected[displayID]?.spaceID }
        }
        return result
    }
    public var isAtOrigin: Bool { selected.mapValues(\.spaceID) == origin.mapValues(\.spaceID) }
    public func validate(map: SpaceMap, configuration: Configuration, desktop: Desktop) throws {
        guard desktop.topology == topology else { throw GridError.stale }
        let actual = DisplayBoards(map: map, configuration: configuration, desktop: desktop)
        for (displayID, entry) in origin {
            guard let display = desktop.displays.first(where: { $0.id == displayID }),
                  Self.current(map: map, display: display, desktop: desktop)?.id == entry.spaceID,
                  let destination = selected[displayID]?.spaceID,
                  (destination == entry.spaceID || actual.eligible(on: display).contains(destination)) else { throw GridError.stale }
            for id in Set([entry.spaceID, destination]) {
                guard let before = spaces.first(where: { $0.id == id }), let now = actual.spaces.first(where: { $0.id == id }),
                      before.rect == now.rect, before.board == now.board, before.nativeWindow == now.nativeWindow,
                      owners[id] == actual.owners[id] else {
                    throw GridError.invalid("El mapa cambió durante el gesto; se canceló la selección")
                }
            }
        }
    }
    public static func current(map: SpaceMap, display: Display, desktop: Desktop) -> Space? {
        if let native = desktop.nativeVisible?[display.monitor] { return map.spaces.first { $0.nativeWindow?.id == native } }
        return map.spaces.first { $0.nativeWindow == nil && $0.workspace == desktop.visible[display.monitor] }
    }
    public static func contents(_ space: Space, desktop: Desktop) -> [WindowInfo] {
        if let native = space.nativeWindow { return (desktop.windows ?? []).filter { $0.identity == native && $0.nativeFullscreen } }
        return (desktop.windows ?? []).filter { $0.workspace == space.workspace && !$0.nativeFullscreen }
    }
    public static func eligible(map: SpaceMap, configuration: Configuration, display: Display, desktop: Desktop) -> Set<String> {
        DisplayBoards(map: map, configuration: configuration, desktop: desktop).eligible(on: display)
    }
    private static func opposite(_ direction: Direction) -> Direction {
        switch direction { case .left: return .right; case .right: return .left; case .up: return .down; case .down: return .up }
    }
}
