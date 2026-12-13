import SwiftUI
import GridCore

/// A numeric window ID can be recycled while the editor is open.
struct LayoutEditorSelection {
    let available: [WindowInfo]
    let members: [WindowInfo]
    let incoming: WindowIdentity?
    let target: WindowIdentity?

    init(windows: [WindowInfo], space: Space, incoming: WindowIdentity?, target: WindowIdentity?) {
        available = windows.filter { !$0.nativeFullscreen && !$0.floating }
        let selected = available.first { $0.identity == incoming }?.identity
        self.incoming = selected
        members = available.filter { $0.workspace == space.workspace }
        self.target = members.first { $0.identity == target && $0.identity != selected }?.identity
    }
    var destinations: [WindowInfo] { members.filter { $0.identity != incoming } }
    var canApply: Bool { incoming != nil && (members.isEmpty || target != nil) }
}

struct LayoutEditorView: View {
    @ObservedObject var model: AppModel
    let space: Space
    let close: () -> Void
    @State private var incoming: WindowIdentity?
    @State private var target: WindowIdentity?
    @State private var placement: GridCore.WindowPlacement = .right

    var body: some View {
        let selection = LayoutEditorSelection(windows: model.desktop?.windows ?? [], space: space, incoming: incoming, target: target)
        let empty = selection.members.isEmpty
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(model.displayName(space)).font(.headline).lineLimit(1)
                Spacer()
                Button("Listo", action: close).keyboardShortcut(.cancelAction)
            }
            if empty {
                Label("Elegí una ventana para empezar a organizar este espacio.", systemImage: "rectangle.badge.plus")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 84)
                    .background(.quaternary, in: MapPresentation.tile)
            } else {
                MiniLayoutView(snapshot: model.layout(space), windows: model.windows(in: space), model: model, spaceID: space.id)
                    .frame(height: 216)
                if selection.members.count > 1 {
                    HStack {
                        Button("Lado a lado") { model.arrange(space.id, layout: "tiles", orientation: "h") }
                        Button("Vertical") { model.arrange(space.id, layout: "tiles", orientation: "v") }
                        Button("Apiladas") { model.arrange(space.id, layout: "accordion", orientation: "h") }
                    }
                }
                Text("Arrastrá al borde de una app para dividir el grupo o al centro para apilar.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            windowPicker("Mover", items: selection.available, selection: Binding(
                get: { selection.incoming }, set: { incoming = $0; target = nil }))
            if !empty {
                windowPicker("Respecto de", items: selection.destinations, selection: Binding(
                    get: { selection.target }, set: { target = $0 }))
            }
            HStack {
                if !empty {
                    Picker("Posición", selection: $placement) {
                        ForEach(GridCore.WindowPlacement.allCases, id: \.self) { Text($0.label).tag($0) }
                    }.labelsHidden().fixedSize()
                    Button("Extraer a nuevo espacio") {
                        if let identity = selection.incoming { model.createSpace(near: space.id, moving: identity) }
                    }.disabled(selection.incoming == nil)
                }
                Spacer()
                Button(empty ? "Mover acá" : "Aplicar") {
                    guard let identity = selection.incoming else { return }
                    if empty { model.moveWindow(identity, to: space.id) }
                    else if let destination = selection.target {
                        model.placeWindow(identity, in: space.id, group: [destination.id], placement: placement)
                    }
                }.disabled(!selection.canApply).buttonStyle(.borderedProminent)
            }
            if let error = model.organizationError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).lineLimit(2).help(error)
            }
        }
        .padding(22).frame(width: 550)
    }

    private func windowPicker(_ title: String, items: [WindowInfo], selection: Binding<WindowIdentity?>) -> some View {
        Picker(title, selection: selection) {
            Text(items.isEmpty ? "Sin ventanas disponibles" : "Elegí una ventana").tag(WindowIdentity?.none)
            ForEach(items) { window in
                Text("\(window.appName) · \(window.title)").lineLimit(1).tag(Optional(window.identity))
            }
        }.disabled(items.isEmpty)
    }
}
