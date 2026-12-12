import AppKit
import GridCore
import SwiftUI

/// Search uses the current inventory. Queries and result selections are not persisted.
struct OrganizerSearch {
    struct Result: Identifiable {
        struct ID: Hashable {
            let display: String
            let space: String
            let window: WindowIdentity?
        }
        let display: Display
        let space: Space
        let window: WindowInfo?
        var id: ID { ID(display: display.id, space: space.id, window: window?.identity) }
        var title: String { window?.appName ?? (space.automaticName == false ? space.name : "Espacio vacío") }
        var detail: String {
            var parts: [String] = []
            if let window, !window.title.isEmpty, window.title != window.appName { parts.append(window.title) }
            if window != nil && space.automaticName == false { parts.append(space.name) }
            if window == nil && space.automaticName == false { parts.append("Espacio vacío") }
            return parts.joined(separator: " · ")
        }
    }

    var query = ""
    var selected: Result.ID?

    func results(in model: AppModel) -> [Result] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        var matches = [Result]()
        for display in model.desktop?.displays ?? [] {
            let cards = model.boardSpaces(display).sorted { ($0.row, $0.column) < ($1.row, $1.column) }
            for card in cards {
                let windows = model.windows(in: card)
                if windows.isEmpty && card.nativeWindow != nil { continue }
                let entries: [WindowInfo?] = windows.isEmpty ? [nil] : windows.sorted { $0.id < $1.id }
                for window in entries {
                    let entry = Result(display: display, space: card, window: window)
                    let text = [entry.title, entry.detail, display.builtin ? "MacBook" : display.name].joined(separator: " ")
                    if terms.allSatisfy({ text.localizedStandardContains($0) }) { matches.append(entry) }
                }
            }
        }
        return matches
    }

    func current(in results: [Result]) -> Result? {
        if let selected { return results.first { $0.id == selected } }
        return results.first
    }

    mutating func step(_ delta: Int, in results: [Result]) {
        guard !results.isEmpty else { selected = nil; return }
        let index = results.firstIndex { $0.id == selected } ?? 0
        selected = results[min(max(index + delta, 0), results.count - 1)].id
    }
}

extension AppModel {
    func beginSearch() {
        guard !editingOrganization, !organizingDrag, !paused, gestureSelection == nil else { return }
        keyboardSelection = nil
        organizerSearch = OrganizerSearch()
    }

    func handleSearchKey(_ event: NSEvent) -> Bool {
        guard var search = organizerSearch,
              event.modifierFlags.intersection([.command, .control, .shift, .option]).isEmpty else { return false }
        switch event.keyCode {
        case 53: organizerSearch = nil
        case 125, 126:
            search.step(event.keyCode == 125 ? 1 : -1, in: search.results(in: self))
            organizerSearch = search
        default: return false
        }
        return true
    }

    func openResult(_ result: OrganizerSearch.Result) {
        openSpace(result.space.id, displayID: result.display.id, focusing: result.window?.identity)
    }
}

struct OrganizerSearchView: View {
    @ObservedObject var model: AppModel
    let search: OrganizerSearch
    @FocusState private var focused: Bool

    var body: some View {
        let results = search.results(in: model)
        let selection = search.current(in: results)
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Buscar una app, ventana o espacio", text: Binding(
                    get: { search.query },
                    set: { model.organizerSearch = OrganizerSearch(query: $0) }))
                    .textFieldStyle(.plain).font(.title3).focused($focused)
                    .onSubmit { if let selection { model.openResult(selection) } }
                Button { model.organizerSearch = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Volver al mapa").toolbarTip("Volver al mapa  Esc")
            }.padding(.horizontal, 8).frame(height: 32).zIndex(1)
            Divider()
            if results.isEmpty {
                ContentUnavailableView("Sin resultados", systemImage: "magnifyingglass",
                                       description: Text("Probá con otro nombre o parte del título."))
            } else {
                GeometryReader { geometry in
                    HStack(spacing: 10) {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(spacing: 3) {
                                    ForEach(results) { result in
                                        row(result, selected: result.id == selection?.id)
                                    }
                                }
                            }
                            .onChange(of: selection?.id) { if let id = selection?.id { proxy.scrollTo(id) } }
                        }
                        if model.previewPreferences.active && geometry.size.width >= 640 {
                            SearchWindowPreview(selection: selection, open: model.openResult)
                                .frame(width: geometry.size.width * 0.52)
                        }
                    }
                }
            }
            Divider()
            HStack {
                if let error = model.organizationError {
                    Text(error).foregroundStyle(.orange).lineLimit(2).help(error)
                } else {
                    Text(results.count == 1 ? "1 resultado" : "\(results.count) resultados")
                    Spacer()
                    Text("↑ ↓  Elegir    ·    ↩  Abrir    ·    Esc  Volver")
                }
            }.foregroundStyle(.secondary).font(.callout).padding(.horizontal, 8).frame(height: 28)
        }
        .padding(12).background(MapGlass()).onAppear { DispatchQueue.main.async { focused = true } }
    }

    private func row(_ result: OrganizerSearch.Result, selected: Bool) -> some View {
        Button { model.openResult(result) } label: {
            HStack(spacing: 10) {
                if let window = result.window {
                    Image(nsImage: ApplicationIcon.image(window)).resizable().scaledToFit().frame(width: 32, height: 32)
                } else {
                    Image(systemName: "rectangle.dashed").font(.title2).frame(width: 32, height: 32).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(result.title).font(.body.weight(.medium)).lineLimit(1)
                    if !result.detail.isEmpty { Text(result.detail).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                }
                Spacer()
                if let window = result.window, window.floating {
                    Image(systemName: window.mode.symbol).foregroundStyle(.secondary).help(window.mode.title)
                }
                if result.window?.nativeFullscreen == true { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                if (model.desktop?.displays.count ?? 0) > 1 {
                    Text(result.display.builtin ? "MacBook" : result.display.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Image(systemName: "return").foregroundStyle(.tint).opacity(selected ? 1 : 0)
            }
            .padding(.horizontal, 10).frame(height: 48).contentShape(Rectangle())
            .background(selected ? Color.accentColor.opacity(0.16) : .clear, in: MapPresentation.tile)
        }.buttonStyle(.plain).accessibilityValue(selected ? "Seleccionado" : "")
            .contextMenu {
                if let window = result.window { WindowModeChoices(model: model, window: window) }
            }
    }
}
