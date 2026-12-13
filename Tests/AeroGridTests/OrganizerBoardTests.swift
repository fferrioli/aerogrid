import AppKit
import SwiftUI
import XCTest
@testable import GridCore
@testable import AeroGrid

@MainActor final class OrganizerBoardTests: XCTestCase {
    let laptop = Display(id: "laptop", monitor: 2, name: "MacBook", builtin: true, width: 1710, height: 1073)
    let external = Display(id: "external", monitor: 1, name: "External", builtin: false, width: 5120, height: 1410)

    private func card(_ id: String, _ column: Int, role: String = "builtin") -> Space {
        var space = Space(id: id, name: id, row: 0, column: column, workspace: id, preferredRole: role)
        space.userCreated = true
        return space
    }

    private func sparseModel() throws -> AppModel {
        var config = Configuration(backendPath: "/usr/bin/false")
        config.targeting = .focused
        var desktop = Desktop(displays: [external, laptop], visible: [1: "wide", 2: "browser"], focusedMonitor: 2)
        var native = WindowInfo(id: 4, workspace: "home", appName: "ChatGPT", nativeFullscreen: true, nativeMonitor: 1)
        native.monitor = 2
        desktop.windows = [WindowInfo(id: 1, workspace: "wide"), WindowInfo(id: 2, workspace: "home"),
                           WindowInfo(id: 3, workspace: "browser", appName: "Dia"), native]
        var map = SpaceMap(configuration: config)
        map.version = 3
        var full = card("chat", 2)
        full.nativeWindow = native.identity
        full.workspace = "home"
        full.preferredDisplay = laptop.id
        map.spaces = [card("wide", 9, role: "external"), card("home", 1), full, card("empty", 9), card("browser", 10)]
        map.fullscreens = [FullscreenLink(spaceID: full.id, homeID: "home", identity: native.identity)]
        return try AppModel(preview: desktop, previewConfiguration: config, previewMap: map)
    }

    func testPickerSearchGestureAndKeyboardAgreeAcrossDisplays() throws {
        let model = try sparseModel()
        defer { try? FileManager.default.removeItem(at: model.directory) }
        let search = OrganizerSearch()
        let results = search.results(in: model)
        XCTAssertEqual(results.compactMap { $0.window?.id }.sorted(), [1, 2, 3, 4])
        XCTAssertEqual(results.first { $0.title == "ChatGPT" }?.display.id, external.id)
        XCTAssertEqual(results.first { $0.title == "Dia" }?.display.id, laptop.id)
        for display in [laptop, external] {
            let selection = try XCTUnwrap(model.boardSelection(on: display))
            let cards = Set(model.boardSpaces(display).map(\.id))
            XCTAssertEqual(cards, selection.eligible[display.id])
            XCTAssertEqual(cards, Set(results.filter { $0.display.id == display.id }.map(\.space.id)))
        }
        var gesture = try XCTUnwrap(model.boardSelection(on: external))
        XCTAssertTrue(gesture.step(.left))
        XCTAssertEqual(gesture.selected[external.id]?.spaceID, "chat")
        model.gestureSelection = gesture
        model.desktop?.windows?[3].nativeMonitor = 2
        XCTAssertTrue(model.boardSpaces(external).contains { $0.id == "chat" })
        model.gestureSelection = nil
        XCTAssertTrue(model.boardSpaces(laptop).contains { $0.id == "chat" })
        XCTAssertFalse(model.boardSpaces(external).contains { $0.id == "chat" })
    }

    func testCompactBoardUsesRealFreeCoordinatesAndKeepsCardSize() throws {
        let model = try sparseModel()
        defer { try? FileManager.default.removeItem(at: model.directory) }
        let spaces = model.boardSpaces(laptop)
        let canvas = BoardCanvas(spaces: spaces, editable: true, reserved: model.displayBoards!.reservedRects(on: laptop))
        let frames = spaces.map { canvas.frame($0.rect) }
        XCTAssertLessThan(canvas.size.width, 800)
        XCTAssertEqual(MapPresentation.boardSize(spaces: spaces, editable: true), canvas.size)
        XCTAssertTrue(frames.allSatisfy { $0.size == CGSize(width: 220, height: 142) })
        let interior = canvas.vacancies.filter { $0.row == 0 && (2...8).contains($0.column) }
        XCTAssertEqual(interior, [GridPoint(row: 0, column: 8)])
        let plus = canvas.vacancyFrame(try XCTUnwrap(interior.first))
        XCTAssertTrue(frames.allSatisfy { !$0.intersects(plus) })
        XCTAssertEqual(spaces.map(\.column), [1, 9, 10])
        XCTAssertEqual(BoardCanvas(spaces: spaces, editable: false).size.width, 680)
    }

    func testBothAxesHandleWideFootprintsAndDistantSignedCoordinates() {
        var first = card("one", -90000)
        first.rect = SpaceRect(row: -70000, column: -90000, width: 2, height: 3)
        var second = card("two", 90000)
        second.row = 70000
        let canvas = BoardCanvas(spaces: [first, second], editable: true)
        XCTAssertLessThan(canvas.size.width, 800)
        XCTAssertLessThan(canvas.size.height, 700)
        let a = canvas.frame(first.rect), b = canvas.frame(second.rect)
        XCTAssertEqual(a.size, CGSize(width: 450, height: 446))
        XCTAssertLessThan(a.maxX, b.minX)
        XCTAssertLessThan(a.maxY, b.minY)
        let targets = canvas.vacancies.map(canvas.vacancyFrame)
        for (index, target) in targets.enumerated() {
            XCTAssertTrue(CGRect(origin: .zero, size: canvas.size).contains(target))
            XCTAssertFalse(target.intersects(a) || target.intersects(b))
            XCTAssertFalse(targets.dropFirst(index + 1).contains { $0.intersects(target) })
        }
    }

    func testClippedPanelRevealsCurrentWindowThenFollowsKeyboardSelection() throws {
        _ = NSApplication.shared
        let model = try sparseModel()
        defer { try? FileManager.default.removeItem(at: model.directory) }
        let bounds = CGRect(x: 0, y: 0, width: 498, height: 302)
        let panel = OrganizerPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: OverviewView(model: model))
        panel.contentView = host
        defer { panel.contentView = nil }
        host.frame = bounds
        func tile(in view: NSView, id: UInt32) -> WindowDragSourceView? {
            if let source = view as? WindowDragSourceView, source.owner?.id == id { return source }
            for child in view.subviews {
                if let result = tile(in: child, id: id) { return result }
            }
            return nil
        }
        func revealed(_ id: UInt32) -> Bool {
            let deadline = Date().addingTimeInterval(1)
            repeat {
                host.layoutSubtreeIfNeeded()
                if let source = tile(in: host, id: id), !source.bounds.isEmpty,
                   source.visibleRect.contains(source.bounds), bounds.contains(source.convert(source.bounds, to: host)) { return true }
                RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            } while Date() < deadline
            return false
        }
        XCTAssertTrue(revealed(3), "The active browser must be visible on first open")
        var selection = try XCTUnwrap(model.boardSelection(on: laptop))
        XCTAssertTrue(selection.step(.left))
        XCTAssertTrue(selection.step(.left))
        model.keyboardSelection = selection
        XCTAssertTrue(revealed(2), "Keyboard movement must reveal the other end of the board")
    }
}

extension OrganizerBoardTests {
    func testSingleCardCanSwitchToOtherScreenAndBackWithoutMenu() throws {
        _ = NSApplication.shared
        let model = try OrganizerSandbox.model()
        defer { try? FileManager.default.removeItem(at: model.directory) }
        model.showSettings = {}
        model.configuration.targeting = .focused
        model.desktop?.focusedMonitor = 2
        model.desktop?.displays[0].name = String(repeating: "Ultra wide ", count: 12)
        let displays = try XCTUnwrap(model.desktop?.displays)
        let builtin = displays[1]
        XCTAssertEqual(model.boardSpaces(builtin).count, 1)
        let compact = MapPresentation.panelSize(displays: [builtin], model: model, editable: true)
        let panel = OrganizerPanel(contentRect: CGRect(origin: .zero, size: compact),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: OverviewView(model: model))
        panel.contentView = host
        panel.organizer = model
        model.resizeOverview = { [weak panel] in panel?.setContentSize($0) }
        defer { panel.contentView = nil }
        func settle() {
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.06))
            host.layoutSubtreeIfNeeded()
        }
        func choose(_ key: String, _ code: UInt16) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
            XCTAssertTrue(host.performKeyEquivalent(with: event))
            settle()
        }
        settle()
        XCTAssertEqual(model.organizerDisplayID, builtin.id)
        XCTAssertEqual(host.frame.size, compact)
        model.keyboardSelection = model.boardSelection(on: builtin)
        try choose("1", 18)
        XCTAssertNil(model.keyboardSelection)
        XCTAssertEqual(model.organizerDisplayID, displays[0].id)
        XCTAssertGreaterThan(host.frame.width, compact.width)
        try choose("0", 29)
        XCTAssertNil(model.organizerDisplayID)
        XCTAssertEqual(host.frame.size, MapPresentation.panelSize(displays: displays, model: model, editable: true))
        try choose("2", 19)
        XCTAssertEqual(model.organizerDisplayID, builtin.id)
        XCTAssertEqual(host.frame.size, compact)
        model.desktop?.displays.removeLast()
        settle()
        XCTAssertEqual(model.organizerDisplayID, displays[0].id)
    }
}
