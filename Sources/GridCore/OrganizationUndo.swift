import Foundation

extension OrganizationUndo {
    /// A visible workspace that is about to disappear must be left before discovery runs again.
    var removedWorkspaces: Set<String> {
        Set(after.spaces.filter { $0.nativeWindow == nil }.map(\.workspace))
            .subtracting(before.spaces.map(\.workspace))
    }

    /// Validate against live ownership and layout, ignoring focus and JSON key order.
    /// Returns whether the operation actually needs to restore backend window state.
    func validateUndo(current: MapCheckpoint, desktop: Desktop) throws -> Bool {
        guard desktop.topology == topology, let windows = desktop.windows, let homes = desktop.windowHomes else {
            throw GridError.stale
        }
        let live = Set(windows.map(\.identity))
        let removed = removedWorkspaces
        guard !homes.contains(where: { removed.contains($0.workspace) && !live.contains($0.identity) }) else {
            throw GridError.unavailable("Esperá a que AeroGrid verifique las ventanas antes de deshacer.")
        }
        func surviving(_ homes: [WindowHome]) -> [WindowIdentity: WindowHome] {
            Dictionary(homes.filter { live.contains($0.identity) }.map { ($0.identity, $0) },
                       uniquingKeysWith: { first, _ in first })
        }
        let expected = Dictionary(after.spaces.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let comparable = current.spaces.map { space -> Space in
            var copy = space
            copy.dormant = expected[space.id]?.dormant
            if expected[space.id]?.foldedRect == nil { copy.foldedRect = nil }
            return copy
        }
        guard comparable == after.spaces, surviving(current.homes) == surviving(after.homes) else {
            throw GridError.invalid("La organización cambió. Se conservaron los cambios más recientes.")
        }
        let moved = surviving(before.homes) != surviving(after.homes)
        // An absent snapshot and an empty root mean the same thing for window restoration.
        let layoutChanged = Set(before.layouts.keys).union(after.layouts.keys).contains { id in
            let old = before.layouts[id].flatMap { try? LayoutSnapshot(json: $0) }
            let new = after.layouts[id].flatMap { try? LayoutSnapshot(json: $0) }
            return !Self.matches(old, new, live: live)
        }
        guard moved || layoutChanged else { return false }
        for (id, json) in after.layouts {
            guard let expected = try? LayoutSnapshot(json: json),
                  let currentJSON = current.layouts[id], let actual = try? LayoutSnapshot(json: currentJSON),
                  Self.matches(expected, actual, live: live) else {
                throw GridError.invalid("La distribución cambió. Se conservaron los cambios más recientes.")
            }
        }
        return true
    }

    private static func matches(_ lhs: LayoutSnapshot?, _ rhs: LayoutSnapshot?, live: Set<WindowIdentity>) -> Bool {
        func tree(_ layout: LayoutSnapshot?) -> LayoutNode? {
            guard let layout, var root = layout.tree.retaining(live, boot: layout.boot) else { return nil }
            // The backend replaces the provisional weight of a lone pane with
            // the display extent on first activation. No split can change here.
            if root.children?.count == 1, root.children?.first?.id != nil {
                root.children?[0].weight = 1
            }
            return root
        }
        func floats(_ layout: LayoutSnapshot?) -> [FloatingLayout] {
            guard let layout else { return [] }
            return layout.floating.filter { live.contains(WindowIdentity(id: $0.id, pid: $0.pid, boot: layout.boot)) }
        }
        return tree(lhs) == tree(rhs) && floatingGeometryMatches(floats(lhs), floats(rhs))
    }
}

private extension WindowHome {
    var identity: WindowIdentity { WindowIdentity(id: id, pid: pid, boot: boot) }
}

func floatingGeometryMatches(_ first: [FloatingLayout], _ second: [FloatingLayout]) -> Bool {
    guard first.count == second.count else { return false }
    let orderedFirst = first.sorted { ($0.id, $0.pid) < ($1.id, $1.pid) }
    let orderedSecond = second.sorted { ($0.id, $0.pid) < ($1.id, $1.pid) }
    return zip(orderedFirst, orderedSecond).allSatisfy { a, b in
        a.id == b.id && a.pid == b.pid && (a.pinned == true) == (b.pinned == true) && abs(a.x - b.x) < 0.000001 && abs(a.y - b.y) < 0.000001
            && abs(a.width - b.width) < 0.000001 && abs(a.height - b.height) < 0.000001
    }
}
