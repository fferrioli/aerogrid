import Foundation

/// An edited fullscreen card sharing a normal workspace keeps its own slot
/// after exit. Give the backend the destination before it tiles the window.
public struct FullscreenExit: Codable, Equatable {
    public let window: WindowIdentity
    public let source: String
    public let destination: String
    public let displayID: String

    static func workspace(for link: FullscreenLink) -> String {
        let key = SpaceMap.derivedIdentity(sourceID: link.spaceID, component: "fullscreen-exit")
        return "grid-exit-" + key.id.dropFirst("derived-".count)
    }

    static func plans(map: SpaceMap, desktop: Desktop, previous: [WindowIdentity: Desktop] = [:]) -> [FullscreenExit] {
        map.fullscreens.compactMap { link in
            guard link.manuallyEdited, link.spaceID != link.homeID,
                  let card = map.spaces.first(where: { $0.id == link.spaceID && $0.nativeWindow == link.identity }),
                  let display = exitDisplay(link.identity, source: card.workspace, desktop: desktop,
                                            previous: previous[link.identity]) else { return nil }
            let destination = workspace(for: link)
            guard !map.spaces.contains(where: { $0.workspace == destination }),
                  !desktop.visible.values.contains(destination),
                  desktop.windows?.contains(where: { $0.workspace == destination }) != true,
                  desktop.windowHomes?.contains(where: { $0.workspace == destination }) != true else { return nil }
            return FullscreenExit(window: link.identity, source: card.workspace, destination: destination, displayID: display.id)
        }
    }

    private static func exitDisplay(_ identity: WindowIdentity, source: String, desktop: Desktop, previous: Desktop?) -> Display? {
        if let window = desktop.windows?.first(where: { $0.id == identity.id }) {
            guard window.identity == identity, window.nativeFullscreen, window.workspace == source else { return nil }
            if let monitor = window.nativeMonitor {
                guard desktop.nativeVisible?[monitor] == identity.id else { return nil }
                return desktop.displays.first { $0.monitor == monitor }
            }
        } else {
            guard desktop.windowHomes?.contains(where: {
                $0.id == identity.id && $0.pid == identity.pid && $0.boot == identity.boot && $0.workspace == source
            }) == true else { return nil }
        }
        // Dock can remove the fullscreen Space before AX reports the exit.
        // Keep the last verified route only while the same desktop is behind it.
        guard let previous, previous.backendSession == desktop.backendSession,
              let old = previous.displays.first(where: { previous.nativeVisible?[$0.monitor] == identity.id }),
              let host = desktop.displays.first(where: { $0.id == old.id }),
              let behind = previous.visible[old.monitor], desktop.visible[host.monitor] == behind,
              desktop.nativeVisible?[host.monitor] == nil else { return nil }
        return host
    }
}

public protocol FullscreenExitRouting: AnyObject {
    func planFullscreenExits(_ exits: [FullscreenExit]) throws
}
