import SwiftUI
import GridCore

struct GestureEdit: Identifiable {
    let id = UUID()
    let original: GestureBinding?
    var value: GestureBinding
}

struct GestureEditor: View {
    @State var edit: GestureEdit
    let inverted: Bool
    let bindings: [GestureBinding]
    let commit: (GestureEdit) -> Void
    @Environment(\.dismiss) private var dismiss

    private var conflict: GestureBinding? {
        bindings.first { $0.id == edit.value.id && $0 != edit.original }
    }

    private var direction: Binding<Direction> {
        Binding(get: { edit.value.direction.mapping(inverted: inverted) },
                set: { edit.value.direction = $0.mapping(inverted: inverted) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(edit.original == nil ? "Nuevo gesto" : "Editar gesto").font(.title2.bold())
            HStack(spacing: 22) {
                GestureTrackpad(chord: GestureChord(edit.value), motion: direction.wrappedValue)
                VStack(alignment: .leading, spacing: 12) {
                    Text("Dedos").fontWeight(.medium)
                    HStack(spacing: 6) {
                        ForEach([3, 4], id: \.self) { count in
                            option("\(count) dedos", selected: edit.value.fingers == count) { edit.value.fingers = count }
                        }
                    }
                    Text("Movimiento de los dedos").fontWeight(.medium)
                    HStack(spacing: 6) {
                        ForEach(Direction.allCases, id: \.self) { motion in
                            option(motion.motionName, icon: "arrow." + motion.rawValue,
                                   selected: motion == direction.wrappedValue) { direction.wrappedValue = motion }
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Teclas opcionales").fontWeight(.medium)
                    Spacer()
                    Button("Sin teclas") { edit.value.modifiers = 0 }.buttonStyle(.link).disabled(edit.value.modifiers == 0)
                }
                HStack(spacing: 6) {
                    key(2, "⌃ Control")
                    key(4, "⌥ Opción")
                    key(1, "⇧ Mayús")
                    key(8, "⌘ Comando")
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Acción").fontWeight(.medium)
                Picker("Acción", selection: Binding(get: { GestureCommand(edit.value) }, set: { $0.apply(to: &edit.value) })) {
                    ForEach(GestureCommand.options, id: \.self) { command in
                        Text(command.label(direction: edit.value.direction)).tag(command)
                    }
                }.labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
                if let conflict {
                    Label("Ya usás este gesto para «\(GestureOptions.title(for: conflict))». Cambiá la dirección, los dedos o las teclas.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(inverted ? "Las direcciones están invertidas." : "El cambio queda en el borrador hasta que lo guardes.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                Spacer()
                Button("Cancelar") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(edit.original == nil ? "Agregar" : "Aplicar") { commit(edit) }
                    .keyboardShortcut(.defaultAction).disabled(conflict != nil || edit.original == edit.value)
            }
        }.padding(24).frame(width: 492)
    }

    private func key(_ mask: Int, _ title: String) -> some View {
        option(title, selected: edit.value.modifiers & mask != 0) { edit.value.modifiers ^= mask }
    }

    private func option(_ title: String, icon: String? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let icon { Image(systemName: icon).font(.body.weight(.semibold)) }
                else { Text(title).font(.callout.weight(.medium)) }
            }
                .frame(maxWidth: .infinity).frame(height: 32)
                .foregroundStyle(selected ? Color.accentColor : .primary)
                .background(selected ? Color.accentColor.opacity(0.12) : .primary.opacity(0.045),
                            in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(selected ? Color.accentColor : .primary.opacity(0.14)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(title).accessibilityAddTraits(selected ? .isSelected : []).help(title)
    }
}
