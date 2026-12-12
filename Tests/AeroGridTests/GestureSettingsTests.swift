import AppKit
import GridCore
import XCTest
@testable import AeroGrid

final class GestureSettingsTests: XCTestCase {
    func testTabsCoverAllBindingsRegardlessOfOrderOrInversion() {
        let defaults = Configuration(backendPath: "/usr/bin/false")
        XCTAssertEqual(GestureChord.tabs(for: defaults.bindings.reversed()),
                       [GestureChord(), GestureChord(fingers: 4), GestureChord(modifiers: 4)])
        var bindings = defaults.bindings
        while let free = GestureOptions.available(in: bindings) { bindings.append(free) }
        let tabs = GestureChord.tabs(for: bindings)
        XCTAssertEqual(tabs.count, 32)
        for inverted in [true, false] {
            let slots = tabs.flatMap { tab in
                Direction.allCases.map { tab.binding(for: $0, inverted: inverted).id }
            }
            XCTAssertEqual(Set(slots), Set(bindings.map(\.id)))
        }
    }

    func testEditorProtectsOtherActionsAndRejectsAnOutdatedEdit() {
        let original = GestureBinding(fingers: 4, direction: .up, scope: .all)
        let other = GestureBinding(fingers: 4, direction: .down, action: "overview")
        var bindings = [original, other]
        var changed = original
        changed.direction = .down
        XCTAssertFalse(GestureOptions.assign(changed, replacing: original, in: &bindings))
        XCTAssertFalse(GestureOptions.assign(changed, replacing: nil, in: &bindings))
        XCTAssertEqual(bindings, [original, other])
        changed.modifiers = 3
        XCTAssertTrue(GestureOptions.assign(changed, replacing: original, in: &bindings))
        XCTAssertFalse(GestureOptions.assign(original, replacing: original, in: &bindings))
        XCTAssertEqual(bindings, [changed, other])
        XCTAssertTrue(GestureOptions.assign(original, replacing: nil, in: &bindings))
        XCTAssertEqual(bindings.count, 3)
    }

    func testNewGesturePrefersAnUnassignedMotionOnTheSelectedTab() throws {
        let tab = GestureChord(fingers: 3, modifiers: 11)
        let bindings = [Direction.left, .up, .down].map { tab.binding(for: $0, inverted: true) }
        let new = try XCTUnwrap(GestureOptions.available(in: bindings, preferring: tab))
        XCTAssertEqual(new.id, tab.binding(for: .right, inverted: true).id)
        var draft = Configuration(backendPath: "/usr/bin/false")
        draft.invert = true
        draft.bindings = [new, new]
        XCTAssertTrue(try XCTUnwrap(GestureOptions.issue(draft)).contains("→ Derecha"))
    }

    func testCommandsRetainTheirScopeWhenNavigatingAndDoNotChangeTheTrigger() {
        var slot = GestureBinding(fingers: 3, modifiers: 15, direction: .up)
        let id = slot.id
        for command in GestureCommand.options {
            command.apply(to: &slot)
            XCTAssertEqual(slot.id, id)
            XCTAssertEqual(GestureCommand(slot), command)
            XCTAssertFalse(command.label(direction: slot.direction).isEmpty)
        }
        XCTAssertEqual(Set(GestureCommand.options.map(\.action)), Set(GestureOptions.actions))
    }

    func testRestoreOnlyResetsGestureControls() {
        var draft = Configuration(backendPath: "/custom/backend")
        draft.targeting = .focused
        draft.displayAssignments = ["external": "custom-display"]
        draft.grids[0].name = "Custom"
        draft.compactMinimumWidth = 720
        let expected = draft
        draft.invert = true
        draft.threshold = 0.31
        draft.bindings = []
        draft.skipEmptySpaces = true
        GestureOptions.restoreGestures(in: &draft)
        XCTAssertEqual(draft, expected)
    }

    @MainActor func testTrialUsesTheDraftAndShowsPhysicalMotionWithoutCommitting() throws {
        _ = NSApplication.shared
        let model = try OrganizerSandbox.model()
        defer { model.stop(); try? FileManager.default.removeItem(at: model.directory) }
        let saved = model.configuration
        let state = model.state
        var draft = saved
        draft.invert = true
        draft.threshold = 0.02
        draft.targeting = .focused
        draft.bindings = [GestureBinding(fingers: 4, modifiers: 2, direction: .right, action: "next-window")]
        model.inputReady = true
        model.testGestures(using: draft)
        XCTAssertTrue(model.testingGestures)
        XCTAssertEqual(model.gestureInputConfiguration, draft)
        var recognizer = ContactGestureRecognizer()
        for x in [0.6, 0.57] {
            let touches = (0..<4).map { TouchSample(id: String($0), x: x, y: 0.5) }
            let events = recognizer.feedEvents(touches, modifiers: 2, displayID: "sample-display",
                                               threshold: model.gestureInputConfiguration.threshold,
                                               invert: model.gestureInputConfiguration.invert)
            for event in events { model.handleContact(event) }
        }
        model.handleContact(.ended)
        let reading = try XCTUnwrap(model.gestureReading)
        XCTAssertEqual(reading.motion, .left)
        XCTAssertEqual(reading.chord, GestureChord(fingers: 4, modifiers: 2))
        XCTAssertEqual(reading.displayID, "sample-display")
        XCTAssertEqual(reading.binding(in: draft)?.action, "next-window")
        XCTAssertNil(reading.binding(in: saved))
        XCTAssertNil(model.gestureSelection)
        XCTAssertFalse(model.hasPendingWork)
        XCTAssertEqual(model.configuration, saved)
        XCTAssertEqual(model.state, state)

        draft.invert = false
        model.testGestures(using: draft)
        XCTAssertNil(model.gestureReading)
        XCTAssertEqual(model.gestureInputConfiguration, draft)
        model.handleContact(.step(RecognizedSwipe(direction: .up, fingers: 3, modifiers: 0, displayID: nil)))
        XCTAssertNil(try XCTUnwrap(model.gestureReading).binding(in: draft))
        model.testingGestures = false
        XCTAssertNil(model.gestureReading)
        XCTAssertEqual(model.gestureInputConfiguration, saved)
        model.testGestures(using: draft)
        model.inputReady = false
        XCTAssertFalse(model.testingGestures)
        XCTAssertEqual(model.gestureInputConfiguration, saved)
        model.testGestures(using: draft)
        XCTAssertFalse(model.testingGestures)
    }
}
