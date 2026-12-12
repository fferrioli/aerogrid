import Foundation
import GridCore
import XCTest
@testable import AeroGrid

final class OrganizerSearchTests: XCTestCase {
    @MainActor func testSearchFindsIndividualTitlesAndAllDisplays() throws {
        let model = try OrganizerSandbox.model()
        defer { try? FileManager.default.removeItem(at: model.directory) }
        let matches = OrganizerSearch(query: "terminal 2").results(in: model)
        XCTAssertEqual(matches.map { $0.window?.id }, [8])
        XCTAssertEqual(OrganizerSearch(query: "macbook notas").results(in: model).first?.window?.id, 9)
        XCTAssertTrue(OrganizerSearch(query: "missing app").results(in: model).isEmpty)
        XCTAssertEqual(OrganizerSearch(query: "  ").results(in: model).count, 8)
    }

    @MainActor func testCustomNamesAndEmptyReservationsAreSearchableWithoutDormantImports() throws {
        let model = try OrganizerSandbox.model()
        defer { try? FileManager.default.removeItem(at: model.directory) }
        var card = Space(name: "Diseño", row: 2, column: 0, workspace: "test-design", preferredRole: "external")
        card.automaticName = false
        card.userCreated = true
        model.state.dynamicMap?.spaces.append(card)
        XCTAssertEqual(model.displayName(card), "Diseño")
        XCTAssertEqual(OrganizerSearch(query: "diseño").results(in: model).map(\.space.id), [card.id])
        XCTAssertEqual(OrganizerSearch(query: "vacío").results(in: model).map(\.space.id), [card.id])
        card.automaticName = true
        XCTAssertEqual(model.displayName(card), "Espacio vacío")
    }

    @MainActor func testChangingOwnerDuringSearchDoesNotOpenReplacement() throws {
        let model = try OrganizerSandbox.model()
        defer { try? FileManager.default.removeItem(at: model.directory) }
        var search = OrganizerSearch(query: "Terminal")
        let matches = search.results(in: model)
        search.step(1, in: matches)
        let selected = try XCTUnwrap(search.current(in: matches))
        let index = try XCTUnwrap(model.desktop?.windows?.firstIndex { $0.identity == selected.window?.identity })
        model.desktop?.windows?[index].pid += 100
        XCTAssertNil(search.current(in: search.results(in: model)))
    }
}

extension OrganizerSearchTests {
    func testEditorAllowsFirstWindowAndInvalidatesReusedIDs() {
        let card = Space(name: "Design", row: 0, column: 0, workspace: "one", preferredRole: "builtin")
        let source = WindowInfo(id: 4, workspace: "two")
        var target = WindowInfo(id: 5, workspace: card.workspace)
        let original = target.identity
        func selection(_ windows: [WindowInfo]) -> LayoutEditorSelection {
            LayoutEditorSelection(windows: windows, space: card, incoming: source.identity, target: original)
        }
        XCTAssertTrue(selection([source]).canApply)
        XCTAssertTrue(selection([source, target]).canApply)
        target.pid += 1
        XCTAssertFalse(selection([source, target]).canApply)
        XCTAssertFalse(selection([target]).canApply)
    }
}
