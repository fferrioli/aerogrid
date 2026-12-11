import SwiftUI
import GridCore

struct GestureTable: View {
    @Binding var bindings: [GestureBinding]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Dedos").frame(width: 52)
                Text("Tecla").frame(width: 83)
                Text("Dirección").frame(width: 105)
                Text("Acción").frame(maxWidth: .infinity)
                Text("Pantallas").frame(width: 90)
                Spacer().frame(width: 24)
            }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
            ForEach(Array(bindings.enumerated()), id: \.offset) { index, binding in
                // A native picker can read its binding again while SwiftUI removes a row.
                let row = Binding(get: { bindings.indices.contains(index) ? bindings[index] : binding },
                                  set: { if bindings.indices.contains(index) { bindings[index] = $0 } })
                HStack(spacing: 6) {
                    Picker("Dedos", selection: row.fingers) { Text("3").tag(3); Text("4").tag(4) }.frame(width: 52)
                    Picker("Tecla", selection: row.modifiers) {
                        ForEach(0..<16, id: \.self) { Text(GestureOptions.modifier($0)).tag($0) }
                    }.frame(width: 83)
                    Picker("Dirección", selection: row.direction) {
                        ForEach(Direction.allCases, id: \.self) { Text(GestureOptions.direction($0)).tag($0) }
                    }.frame(width: 105)
                    Picker("Acción", selection: row.action) {
                        ForEach(GestureOptions.actions, id: \.self) { Text(GestureOptions.name($0)).tag($0) }
                    }.frame(maxWidth: .infinity)
                    if binding.action == "navigate" {
                        Picker("Pantallas", selection: row.scope) {
                            Text("Activa").tag(Scope.active); Text("Todas").tag(Scope.all)
                        }.frame(width: 90)
                    } else { Text("—").foregroundStyle(.secondary).frame(width: 90) }
                    Button { if bindings.indices.contains(index) { bindings.remove(at: index) } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.plain).frame(width: 24).help("Eliminar gesto").accessibilityLabel("Eliminar gesto \(index + 1)")
                }.labelsHidden().pickerStyle(.menu).controlSize(.small)
            }
            Divider()
            Button {
                if let next = GestureOptions.available(in: bindings) { bindings.append(next) }
            } label: { Label("Agregar gesto", systemImage: "plus") }
                .disabled(GestureOptions.available(in: bindings) == nil)
        }.padding(.vertical, 4)
    }
}
