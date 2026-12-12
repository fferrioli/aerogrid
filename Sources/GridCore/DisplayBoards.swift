import Foundation

/// One observation of card positions and display membership for the organizer and navigation.
/// Physical placement can differ from the saved board, particularly for native fullscreen.
public struct DisplayBoards: Equatable {
    public let spaces: [Space]
    private let displaysBySpace: [String: Set<String>]
    private let destinations: Set<String>
    private(set) var owners: [String: Set<WindowIdentity>] = [:]
    private var reservations: [String: [SpaceRect]] = [:]

    public init(map: SpaceMap, configuration: Configuration, desktop: Desktop) {
        let combined = desktop.displays.count == 1
        var projected = map.projectedSpaces(combined: combined)
        var membership: [String: Set<String>] = [:]
        var allowed = Set<String>()
        var occupied: [String: [SpaceRect]] = [:]
        var visiting: [Int] = []
        var unassigned: [Int] = []

        for index in projected.indices where !projected[index].isDormant {
            let space = projected[index]
            let windows = NavigationSelection.contents(space, desktop: desktop)
            owners[space.id] = Set(windows.map(\.identity))
            let displays = Self.resolve(space, windows: windows, desktop: desktop, configuration: configuration)
            membership[space.id] = Set(displays.map(\.id))
            if space.nativeWindow != nil {
                // Keep a temporarily unobservable card on the map without activating an unverified window.
                if let window = windows.first, displays.contains(where: { $0.monitor == window.nativeMonitor }) {
                    allowed.insert(space.id)
                }
            } else if space.userCreated || !windows.isEmpty {
                allowed.insert(space.id)
            }
            if combined { continue }
            for display in desktop.displays where configuration.role(of: display) == space.board && !displays.contains(display) {
                reservations[display.id, default: []].append(space.rect)
            }
            if displays.isEmpty {
                unassigned.append(index)
                continue
            }
            if displays.contains(where: { configuration.role(of: $0) == space.board }) {
                for display in displays { occupied[display.id, default: []].append(space.rect) }
            } else {
                visiting.append(index)
            }
        }

        // Different boards may use identical coordinates. Seat visitors after the resident
        // cards so an arriving fullscreen can never cover a saved card or change its slot.
        for index in visiting.sorted(by: { projected[$0].id < projected[$1].id }) {
            let space = projected[index]
            let displays = membership[space.id] ?? []
            let taken = displays.flatMap { occupied[$0] ?? [] }
            if taken.contains(where: { $0.overlaps(space.rect) }) {
                projected[index].rect = SpacePlacement.nearestVacancy(near: space.rect, occupied: taken,
                    width: space.rect.width, height: space.rect.height)
            }
            for id in displays { occupied[id, default: []].append(projected[index].rect) }
        }
        // With several externals and the lid closed, a saved laptop card can have no
        // live host. Keep such cards accessible below the surviving board, out of its lanes.
        if let fallback = desktop.displays.min(by: { $0.id < $1.id }), !unassigned.isEmpty {
            var row = occupied[fallback.id]?.map(\.bottom).max() ?? 0
            let groups = Dictionary(grouping: unassigned) { projected[$0].board }
            for board in groups.keys.sorted() {
                guard let indices = groups[board], let first = indices.map({ projected[$0].row }).min() else { continue }
                let offset = row - first
                for index in indices {
                    projected[index].row += offset
                    row = max(row, projected[index].rect.bottom)
                    membership[projected[index].id] = [fallback.id]
                }
            }
        }
        spaces = projected
        displaysBySpace = membership
        destinations = allowed
    }

    public func contains(_ id: String, on display: Display) -> Bool {
        displaysBySpace[id]?.contains(display.id) == true
    }

    public func spaces(on display: Display) -> [Space] {
        spaces.filter { contains($0.id, on: display) }
    }

    public func eligible(on display: Display) -> Set<String> {
        destinations.filter { contains($0, on: display) }
    }

    /// Slots temporarily in use on another display are still reserved on the saved board.
    public func reservedRects(on display: Display) -> [SpaceRect] {
        reservations[display.id] ?? []
    }

    private static func resolve(_ space: Space, windows: [WindowInfo], desktop: Desktop,
                                configuration: Configuration) -> [Display] {
        let displays = desktop.displays
        guard displays.count > 1 else { return displays }
        if let native = space.nativeWindow {
            // A normal sibling can share this workspace. Only the exact owner tells us
            // which monitor hosts this particular native Space.
            if let physical = displays.first(where: { $0.monitor == windows.first?.nativeMonitor }) { return [physical] }
            if let visible = displays.first(where: { desktop.nativeVisible?[$0.monitor] == native.id }) { return [visible] }
        } else if let visible = displays.first(where: { desktop.visible[$0.monitor] == space.workspace }) {
            return [visible]
        }
        if let assigned = displays.first(where: { $0.id == space.preferredDisplay }) { return [assigned] }
        let matching = displays.filter { configuration.role(of: $0) == space.preferredRole }
        if matching.count == 1 { return matching }
        let candidates = matching.isEmpty ? displays : matching
        if let monitor = windows.compactMap(\.monitor).first,
           let host = candidates.first(where: { $0.monitor == monitor }) { return [host] }
        // Unbound workspaces can still be reached by coordinated moves on shared external boards.
        return matching
    }
}

extension Configuration {
    package func role(of display: Display) -> String {
        displayAssignments.first { $0.value == display.id }?.key ?? (display.builtin ? "builtin" : "external")
    }
}

extension Desktop {
    /// A captured display that disappeared must never fall through to a different monitor.
    func targetDisplay(id: String?) throws -> Display {
        let target = displays.first { display in
            id.map { display.id == $0 } ?? (display.monitor == focusedMonitor)
        }
        guard let target else { throw GridError.stale }
        return target
    }
}
