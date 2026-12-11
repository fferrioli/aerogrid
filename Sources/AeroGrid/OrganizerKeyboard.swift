import AppKit
import GridCore

extension AppModel {
    var keyboardSpaceID: String? {
        guard let selection = keyboardSelection else { return nil }
        return selection.selected[selection.originDisplayID]?.spaceID
    }

    func boardSelection(on display: Display) -> NavigationSelection? {
        if let gestureSelection { return gestureSelection }
        if let keyboardSelection, keyboardSelection.originDisplayID == display.id { return keyboardSelection }
        guard let desktop, let map = state.dynamicMap else { return nil }
        var options = configuration
        // An empty card remains reachable for deletion even when swipes skip it.
        options.skipEmptySpaces = nil
        return try? NavigationSelection(map: map, configuration: options, desktop: desktop, scope: .active, displayID: display.id)
    }

    func handleOrganizerKey(_ event: NSEvent) -> Bool {
        guard overviewVisible, backendReady, !paused, !editingOrganization, !organizingDrag,
              !organizationMenuOpen, gestureSelection == nil,
              event.modifierFlags.intersection([.control, .command, .option, .shift]).isEmpty,
              let desktop, let map = state.dynamicMap else { return false }
        if let current = keyboardSelection,
           (current.spaces != projectedSpaces || (try? current.validate(map: map, configuration: configuration, desktop: desktop)) == nil) {
            keyboardSelection = nil
        }
        let arrows: [UInt16: Direction] = [123: .left, 124: .right, 125: .down, 126: .up]
        if let direction = arrows[event.keyCode] {
            let id = keyboardSelection?.originDisplayID ?? organizerDisplayID ?? targetDisplay()
            guard let display = desktop.displays.first(where: { $0.id == id }) ?? desktop.displays.first,
                  var selection = boardSelection(on: display) else { return false }
            selection.step(direction)
            keyboardSelection = selection
            return true
        }
        guard let selection = keyboardSelection, let id = keyboardSpaceID,
              let space = spaces.first(where: { $0.id == id }) else { return false }
        switch event.keyCode {
        case 36, 76:
            if !event.isARepeat { openSpace(id, displayID: selection.originDisplayID) }
        case 51, 117:
            if !event.isARepeat && space.nativeWindow == nil && windows(in: space).isEmpty {
                keyboardSelection = nil
                removeEmptySpace(id)
            }
        default: return false
        }
        return true
    }
}
