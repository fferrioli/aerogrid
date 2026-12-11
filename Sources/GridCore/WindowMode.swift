import Foundation

public enum WindowMode: String, CaseIterable {
    case tiled, floating, pinned

    public var title: String {
        switch self {
        case .tiled: "En mosaico"
        case .floating: "Flotante"
        case .pinned: "Flotante por encima"
        }
    }
}

public extension WindowInfo {
    var mode: WindowMode { !floating ? .tiled : pinned == true ? .pinned : .floating }
    var canChangeMode: Bool { !nativeFullscreen && nativeSpace != "fullscreen" }
}

extension LayoutSnapshot {
    /// Only reuse the old slot if no intervening edit changed the other panes.
    /// The backend measures the sole remaining pane when the board is shown.
    private func samePanes(as other: LayoutNode) -> Bool {
        func measured(_ node: LayoutNode) -> LayoutNode {
            var copy = node
            if copy.children?.count == 1, copy.children?.first?.id != nil { copy.children?[0].weight = 1 }
            return copy
        }
        return measured(tree) == measured(other)
    }

    func changingMode(of window: WindowInfo, to mode: WindowMode, in space: Space,
                      display: Display, history: [OrganizationUndo]) throws -> LayoutSnapshot {
        guard window.boot == boot, window.workspace == space.workspace, window.canChangeMode else { throw GridError.stale }
        let id = window.id, pid = window.pid
        func member(_ item: FloatingLayout) -> Bool { item.id == id && item.pid == pid }
        func contains(_ node: LayoutNode) -> Bool {
            node.id == id && node.pid == pid || node.children?.contains(where: contains) == true
        }
        let frame = floating.first(where: member)
        guard (frame != nil) == window.floating, contains(tree) != window.floating else { throw GridError.stale }
        var result = self
        if let index = floating.firstIndex(where: member), mode != .tiled {
            result.floating[index].pinned = mode == .pinned ? true : nil
            return result
        }
        // The bounded undo history holds the actual positions, without a second
        // store keyed by window numbers that could outlive their owner.
        var oldFrame: FloatingLayout?
        var oldTree: LayoutNode?
        for action in history.reversed() {
            guard let a = action.before.layouts[space.id], let b = action.after.layouts[space.id],
                  let before = try? LayoutSnapshot(json: a), let after = try? LayoutSnapshot(json: b),
                  before.boot == boot, after.boot == boot else { continue }
            if mode == .tiled, contains(before.tree), after.floating.contains(where: member) {
                if samePanes(as: after.tree) { oldTree = before.tree }
                break
            }
            if mode != .tiled, contains(after.tree), let prior = before.floating.first(where: member) {
                oldFrame = prior
                break
            }
        }
        if mode == .tiled {
            result.floating.removeAll(where: member)
            if let oldTree { result.tree = oldTree }
            else {
                var children = tree.children ?? []
                let weight = children.isEmpty ? 1 : children.reduce(0) { $0 + $1.weight } / Double(children.count)
                children.append(LayoutNode(id: id, pid: pid, weight: weight))
                result.tree.children = children
            }
        } else {
            func removing(_ node: LayoutNode) -> LayoutNode? {
                if let leaf = node.id { return leaf == id ? nil : node }
                var group = node
                group.children = node.children?.compactMap(removing)
                return group.children?.isEmpty == false ? group : nil
            }
            result.tree.children = tree.children?.compactMap(removing) ?? []
            let width = min(0.48, 600 / max(1, display.width))
            let height = min(0.62, 480 / max(1, display.height))
            let offset = Double(floating.count % 5) * 0.035
            var item = oldFrame ?? FloatingLayout(id: id, pid: pid, x: 0.94 - width - offset,
                                                  y: 0.09 + offset, width: width, height: height)
            item.pinned = mode == .pinned ? true : nil
            result.floating.append(item)
        }
        return result
    }
}
