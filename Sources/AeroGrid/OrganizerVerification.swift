import Foundation
import GridCore

/// Installed controller and bundled CLI, scoped to the runner's disposable window owner.
enum OrganizerVerification {
    static func run(token: String) throws {
        let (directory, request) = try FixtureSession.verificationRequest(token: token)
        let backend = AeroSpaceBackend(path: FixtureSession.backend)
        let desktop = try request.fixtureDesktop(backend.desktop())
        let fixtures = (desktop.windows ?? []).filter {
            $0.pid == request.pid && $0.workspace == request.workspace && $0.title.hasPrefix("AeroGrid Verification ")
        }
        guard fixtures.count == 3, let window = fixtures.first else { throw GridError.stale }
        let identities = Set(fixtures.map(\.identity))
        let ids = Set(fixtures.map(\.id))
        let display = request.display
        let origin = request.workspace
        var allowed = Set([origin])
        backend.filterDesktop = { current in
            guard current.backendSession == request.originalBackend, current.topology == desktop.topology,
                  let homes = current.windowHomes, let windows = current.windows else { throw GridError.stale }
            let mine = windows.filter { $0.pid == request.pid }
            guard Set(mine.map(\.identity)) == identities, mine.allSatisfy({ !$0.nativeFullscreen }),
                  Set(homes.filter { $0.pid == request.pid }.map(\.id)) == ids else { throw GridError.stale }
            // A drop on + generates exactly one new workspace. Accept it only on
            // the verified moving window, and include it in the teardown check.
            for member in mine where !allowed.contains(member.workspace) {
                guard allowed.count == 1, member.identity == window.identity,
                      member.workspace.range(of: "^grid-space-[0-9a-fA-F]{32}$", options: .regularExpression) != nil
                else { throw GridError.stale }
                allowed.insert(member.workspace)
                try JSONEncoder().encode(allowed.sorted()).write(
                    to: directory.appendingPathComponent("fixture-workspaces.json"), options: .atomic)
            }
            guard homes.allSatisfy({ allowed.contains($0.workspace) == ($0.pid == request.pid) }),
                  let visible = current.visible[display.monitor], allowed.contains(visible),
                  current.nativeVisible?[display.monitor] == nil else { throw GridError.stale }
            var result = current
            result.windows = mine
            result.windowHomes = homes.filter { $0.pid == request.pid }
            result.visible = [display.monitor: visible]
            result.nativeVisible = [:]
            if let focused = current.focusedWindow, !ids.contains(focused) { result.focusedWindow = nil }
            return result
        }

        let role = display.builtin ? "builtin" : "external"
        var config = Configuration(backendPath: FixtureSession.backend)
        let cell = Cell(id: origin, row: 0, column: 0, name: "Verification", workspace: origin)
        config.grids = [Grid(id: "fixture", name: "Fixture", displayRole: role, cells: [cell])]
        config.displayAssignments = [role: display.id]
        let engine = try DynamicEngine(configuration: config, backend: backend, store: Store(directory: directory))
        try engine.refresh()
        let temporary = try engine.createSpace(nearID: origin, displayID: display.id, moving: window.identity)
        guard engine.map.spaces.contains(where: { $0.id == temporary && $0.createdForWindow == true }) else {
            throw GridError.invalid("Missing temporary card")
        }
        try engine.navigate(.right, scope: .active, displayID: display.id)
        guard engine.currentSpace(on: display)?.id == temporary else { throw GridError.invalid("Wrong destination") }
        try engine.moveWindow(window.identity, to: origin)
        try engine.refresh()
        guard !engine.map.spaces.contains(where: { $0.id == temporary }), engine.currentSpace(on: display)?.id == origin,
              Set(try backend.windows(workspace: origin)) == ids else { throw GridError.invalid("Unexpected empty card or window homes") }
        try engine.undo()
        guard let restored = engine.map.spaces.first(where: { $0.id == temporary }),
              try backend.windows(workspace: restored.workspace) == [window.id] else {
            throw GridError.invalid("Undo did not restore both window and space")
        }
        try engine.jump(cellID: restored.id, displayID: display.id, focusing: window.identity)
        try engine.undo()
        try engine.refresh()
        guard engine.currentSpace(on: display)?.id == origin, engine.map.spaces.count == 1,
              Set(try backend.windows(workspace: origin)) == ids else { throw GridError.invalid("Undo left a visible orphan") }

        let original = try LayoutSnapshot(json: backend.snapshot(workspace: origin))
        func change(_ mode: WindowMode) throws {
            guard let live = try backend.desktop().windows?.first(where: { $0.identity == window.identity }) else { throw GridError.stale }
            try engine.setWindowMode(mode, for: live)
            let current = try LayoutSnapshot(json: backend.snapshot(workspace: origin))
            let frame = current.floating.first { $0.id == window.id && $0.pid == window.pid }
            guard (frame != nil) == (mode != .tiled), (frame?.pinned == true) == (mode == .pinned),
                  current.tree.ids.contains(window.id) == (mode == .tiled),
                  Set(current.tree.ids + current.floating.map(\.id)) == ids else {
                throw GridError.invalid("Inconsistent floating window membership")
            }
        }
        try change(.floating)
        try change(.pinned)
        try change(.tiled)
        guard try LayoutSnapshot(json: backend.snapshot(workspace: origin)).tree.ids == original.tree.ids else {
            throw GridError.invalid("Returning to tiles changed the original order")
        }
        try engine.undo()
        guard try backend.desktop().windows?.first(where: { $0.identity == window.identity })?.mode == .pinned else {
            throw GridError.invalid("Undo lost the pin")
        }
        try engine.undo()
        try engine.undo()
        guard try LayoutSnapshot(json: backend.snapshot(workspace: origin)).tree.ids == original.tree.ids else {
            throw GridError.invalid("Undo did not recover the tiles")
        }
    }
}
