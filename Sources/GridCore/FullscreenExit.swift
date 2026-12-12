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

    static func plans(map: SpaceMap, desktop: Desktop) -> [FullscreenExit] {
        map.fullscreens.compactMap { link in
            guard link.manuallyEdited, link.spaceID != link.homeID,
                  let card = map.spaces.first(where: { $0.id == link.spaceID && $0.nativeWindow == link.identity }),
                  let window = desktop.windows?.first(where: { $0.identity == link.identity }),
                  window.nativeFullscreen, window.workspace == card.workspace,
                  let display = desktop.displays.first(where: { $0.monitor == window.nativeMonitor }),
                  desktop.nativeVisible?[display.monitor] == window.id else { return nil }
            let destination = workspace(for: link)
            guard !map.spaces.contains(where: { $0.workspace == destination }),
                  !desktop.visible.values.contains(destination),
                  desktop.windows?.contains(where: { $0.workspace == destination }) != true,
                  desktop.windowHomes?.contains(where: { $0.workspace == destination }) != true else { return nil }
            return FullscreenExit(window: window.identity, source: window.workspace, destination: destination, displayID: display.id)
        }
    }
}

public protocol FullscreenExitRouting: AnyObject {
    func planFullscreenExits(_ exits: [FullscreenExit]) throws
}
