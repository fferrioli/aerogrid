import SwiftUI
import GridCore

struct GestureSettings: View {
    @ObservedObject var model: AppModel
    @Binding var draft: Configuration
    @State private var chord: GestureChord
    @State private var distanceLimit: Double
    @State private var motion: Direction = .right
    @State private var editor: GestureEdit?
    @State private var menu: Direction?
    @State private var confirmingReset = false

    init(model: AppModel, draft: Binding<Configuration>) {
        self.model = model
        _draft = draft
        _chord = State(initialValue: GestureChord.tabs(for: draft.wrappedValue.bindings).first ?? GestureChord())
        // Keep the scale stable while dragging, including imported distances above 15%.
        _distanceLimit = State(initialValue: max(0.15, model.configuration.threshold, draft.wrappedValue.threshold))
    }

    private var chords: [GestureChord] {
        let configured = GestureChord.tabs(for: draft.bindings)
        return configured.contains(chord) ? configured : configured + [chord]
    }

    private func slot(_ direction: Direction) -> GestureBinding {
        chord.binding(for: direction, inverted: draft.invert)
    }

    private func binding(_ direction: Direction) -> GestureBinding? {
        let id = slot(direction).id
        return draft.bindings.first { $0.id == id }
    }

    var body: some View {
        SettingsCard {
            combinations
            Divider()
            HStack(spacing: 18) {
                illustration.frame(width: 188)
                Divider().padding(.vertical, 6)
                VStack(spacing: 2) {
                    ForEach(Direction.allCases, id: \.self) { direction in
                        row(direction)
                    }
                }
            }.fixedSize(horizontal: false, vertical: true).padding(12)
            if !model.inputReady || model.paused {
                Divider()
                Label(model.paused ? "Reanudá AeroGrid para probar gestos." : "Revisá el acceso de AeroGrid en General para probar los gestos.",
                      systemImage: "info.circle").font(.callout).foregroundStyle(.secondary).padding(14)
            }
        }
        .sheet(item: $editor) { edit in
            GestureEditor(edit: edit, inverted: draft.invert, bindings: draft.bindings) { result in
                guard GestureOptions.assign(result.value, replacing: result.original, in: &draft.bindings) else { return }
                chord = GestureChord(result.value)
                motion = result.value.direction.mapping(inverted: draft.invert)
                editor = nil
            }
        }
        .onReceive(model.$gestureReading) { reading in
            if let reading { chord = reading.chord; motion = reading.motion }
        }
        .onChange(of: draft.bindings) {
            let tabs = GestureChord.tabs(for: draft.bindings)
            if !tabs.contains(chord), let first = tabs.first { chord = first }
        }
        behavior
        HStack {
            Button("Restablecer gestos…") { confirmingReset = true }
                .confirmationDialog("¿Restablecer los gestos?", isPresented: $confirmingReset, titleVisibility: .visible) {
                    Button("Restablecer gestos") { GestureOptions.restoreGestures(in: &draft) }
                    Button("Cancelar", role: .cancel) {}
                } message: {
                    Text("El borrador volverá a las combinaciones, la distancia y las opciones de navegación originales. Podés revertirlo antes de guardar.")
                }
            Spacer()
            Button { model.openTrackpadSettings() } label: { Label("Ajustes del trackpad…", systemImage: "arrow.up.forward.app") }
        }
        DisclosureGroup("Si macOS también responde al gesto") {
            Text("Revisá Mission Control, Exposé y pantalla completa en Trackpad → Más gestos. Para el arrastre con tres dedos, revisá Accesibilidad → Control del puntero.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
        }.font(.callout)
    }

    private var combinations: some View {
        let tabs = chords
        let next = GestureOptions.available(in: draft.bindings, preferring: chord)
        return HStack(spacing: 12) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(tabs, id: \.self) { tab in
                            let selected = tab == chord
                            Button { chord = tab } label: {
                                Text(tab.title).font(.system(size: 13, weight: selected ? .semibold : .medium))
                                    .padding(.horizontal, 13).frame(height: 30)
                                    .foregroundStyle(selected ? Color.accentColor : .primary)
                                    .background(selected ? Color.accentColor.opacity(0.13) : .clear,
                                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : []).id(tab)
                            .help("Ver acciones con \(tab.title)")
                        }
                    }
                }.scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .onChange(of: chord, initial: true) { proxy.scrollTo(chord, anchor: .center) }
            }
            .frame(height: 32)
            if tabs.count > 3 {
                Menu {
                    Picker("Combinación", selection: $chord) {
                        ForEach(tabs, id: \.self) { tab in Text(tab.title).tag(tab) }
                    }.pickerStyle(.inline)
                } label: { Image(systemName: "list.bullet") }
                    .menuStyle(.borderlessButton).fixedSize()
                    .accessibilityLabel("Todas las combinaciones").help("Ver todas las combinaciones")
            }
            Button {
                if let next { editor = GestureEdit(original: nil, value: next) }
            } label: { Label("Nuevo gesto", systemImage: "plus") }
                .fixedSize().disabled(next == nil)
                .help(next == nil ? "Todas las combinaciones tienen una acción" : "Agregar un gesto al borrador")
        }.padding(.horizontal, 14).padding(.vertical, 11)
    }

    private var illustration: some View {
        VStack(spacing: 14) {
            GestureTrackpad(chord: chord, motion: motion, listening: model.testingGestures)
            VStack(spacing: 3) {
                Text("Deslizá \(motion.movement)").fontWeight(.semibold)
                Text(chord.title).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ direction: Direction) -> some View {
        let assigned = binding(direction)
        let highlighted = direction == motion
        return Button {
            if model.testingGestures { model.testingGestures = false }
            motion = direction
            menu = direction
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "arrow." + direction.rawValue).font(.system(size: 14, weight: .semibold))
                    .frame(width: 29, height: 29)
                    .foregroundStyle(highlighted ? Color.accentColor : .secondary)
                    .background(highlighted ? Color.accentColor.opacity(0.15) : .primary.opacity(0.055),
                                in: RoundedRectangle(cornerRadius: 8))
                Text(direction.motionName).foregroundStyle(.secondary).frame(width: 68, alignment: .leading)
                if let assigned {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(GestureOptions.title(for: assigned)).fontWeight(.medium)
                        Text(GestureOptions.detail(for: assigned)).font(.caption).foregroundStyle(.secondary)
                    }
                } else { Text("Asignar acción").foregroundStyle(.tint) }
                Spacer(minLength: 3)
                Image(systemName: assigned == nil ? "plus" : "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 48)
            .background(highlighted ? Color.accentColor.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Deslizar \(direction.movement) con \(chord.title)")
        .accessibilityValue(assigned.map { GestureCommand($0).label(direction: $0.direction) } ?? "Sin acción")
        .onHover { hover in if hover && menu == nil && !model.testingGestures { motion = direction } }
        .popover(isPresented: Binding(get: { menu == direction }, set: { if !$0 && menu == direction { menu = nil } })) {
            actionMenu(direction, assigned: assigned)
        }
    }

    private func actionMenu(_ direction: Direction, assigned: GestureBinding?) -> some View {
        let value = assigned ?? slot(direction)
        return VStack(alignment: .leading, spacing: 3) {
            Text("\(chord.title) · \(direction.motionName)").font(.callout.weight(.semibold))
                .foregroundStyle(.secondary).padding(8)
            ForEach(GestureCommand.options, id: \.self) { command in
                ActionChoice(title: command.label(direction: value.direction), selected: assigned.map(GestureCommand.init) == command) {
                    var result = value
                    command.apply(to: &result)
                    menu = nil
                    GestureOptions.assign(result, replacing: assigned, in: &draft.bindings)
                }
            }
            if let assigned {
                Divider().padding(.vertical, 4)
                ActionChoice(title: "Editar combinación…", symbol: "pencil") {
                    menu = nil
                    editor = GestureEdit(original: assigned, value: assigned)
                }
                ActionChoice(title: "Quitar acción", symbol: "minus.circle") {
                    menu = nil
                    draft.bindings.removeAll { $0 == assigned }
                }
            }
        }.padding(8).frame(width: 286)
    }

    private var behavior: some View {
        SettingsSection(title: "Navegación") {
            SettingsRow(symbol: "ruler", title: "Distancia mínima", detail: "Un valor menor requiere menos recorrido.") {
                HStack(spacing: 10) {
                    Slider(value: Binding(get: { draft.threshold }, set: { draft.threshold = ($0 * 200).rounded() / 200 }),
                           in: 0.01...distanceLimit)
                        .frame(width: 152).accessibilityLabel("Distancia mínima")
                        .accessibilityValue(draft.threshold.formatted(.percent.precision(.fractionLength(1))))
                    Text(draft.threshold.formatted(.percent.precision(.fractionLength(1))))
                        .monospacedDigit().frame(width: 55, alignment: .trailing)
                }
            }
            SettingsDivider()
            SettingsSwitch(symbol: "arrow.left.arrow.right", title: "Invertir direcciones",
                           detail: draft.invert ? "Los espacios avanzan en sentido opuesto a los dedos." : "Los espacios siguen el movimiento de los dedos.",
                           isOn: $draft.invert)
            SettingsDivider()
            SettingsSwitch(symbol: "rectangle.dashed", title: "Saltar espacios vacíos",
                           detail: "Al deslizar, pasá directo al siguiente espacio con ventanas.",
                           isOn: Binding(get: { draft.skipEmptySpaces == true }, set: { draft.skipEmptySpaces = $0 ? true : nil }))
        }
    }
}

private struct ActionChoice: View {
    let title: String
    var selected = false
    var symbol: String? = nil
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol ?? "checkmark").font(.callout).frame(width: 15).opacity(selected || symbol != nil ? 1 : 0)
                Text(title).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).frame(minHeight: 28).contentShape(Rectangle())
            .foregroundStyle(hovered ? Color.white : .primary)
            .background(hovered ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 6))
        }.buttonStyle(.plain).onHover { hovered = $0 }
            .accessibilityLabel(title).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Stays visible while adjusting the recognition distance further down the page.
struct GestureTestResult: View {
    let reading: GestureReading?
    let draft: Configuration
    let displays: [Display]

    var body: some View {
        if let reading {
            let binding = reading.binding(in: draft)
            let display = displays.first { $0.id == reading.displayID }
            let target = binding?.action == "navigate" && binding?.scope == .all
                ? "Todas las pantallas" : display?.name ?? "Pantalla activa"
            let result = binding.map { "\(GestureOptions.title(for: $0)) · \(target)" } ?? "Sin acción"
            Label {
                Text("\(reading.chord.title) \(reading.motion.movement) → \(result)")
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: binding == nil ? "questionmark.circle" : "checkmark.circle.fill").foregroundStyle(.tint)
            }
        } else {
            Text("Probá el borrador con tres o cuatro dedos. Las ventanas no se mueven.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
