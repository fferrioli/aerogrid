import SwiftUI
import GridCore

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var draft: Configuration
    @State private var page: SettingsPage
    @State private var failure = ""
    @State private var saving = false
    @State private var editingJSON = false
    @State private var json = ""
    @State private var jsonError = ""
    @AppStorage(OverviewPreferences.hover) private var openOnHover = true
    @AppStorage(OverviewPreferences.delay) private var delay = OverviewPreferences.defaultDelay

    init(model: AppModel, page: SettingsPage = .general) {
        self.model = model
        _draft = State(initialValue: model.configuration)
        _page = State(initialValue: page)
    }

    private var dirty: Bool { draft != model.configuration }
    private var issue: String? {
        if draft.grids != model.configuration.grids { return "Este archivo usa otro mapa. Organizá los espacios desde el panel." }
        return GestureOptions.issue(draft)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                Text(page.title).font(.title2.bold()).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22).padding(.top, 18)
                Form {
                    switch page {
                    case .general: general
                    case .spaces: spaces
                    case .gestures: gestures
                    case .advanced: advanced
                    }
                }.formStyle(.grouped).id(page).disabled(saving)
                Divider()
                footer
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 820, idealWidth: 900, minHeight: 480, idealHeight: 640)
        .onChange(of: dirty) { model.settingsDirty = dirty }
        .onChange(of: draft) { failure = "" }
        .onChange(of: page) { stopTesting() }
        .onDisappear { stopTesting() }
        .sheet(isPresented: $editingJSON) { editor }
    }

    private func stopTesting() {
        if model.testingGestures { model.testingGestures = false }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 9) {
                Image(systemName: "square.grid.3x3.fill").font(.title2).foregroundStyle(.white)
                    .frame(width: 34, height: 34).background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 9))
                Text("AeroGrid").font(.title3.bold())
            }.padding(.leading, 6).padding(.bottom, 18)
            ForEach(SettingsPage.allCases, id: \.self) { item in
                Button { page = item } label: {
                    HStack {
                        Image(systemName: item.symbol).frame(width: 22).foregroundStyle(page == item ? Color.white : .accentColor)
                        Text(item.title)
                        Spacer()
                    }.padding(9).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(page == item ? Color.white : .primary)
                    .background(page == item ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 7))
                    .accessibilityAddTraits(page == item ? .isSelected : [])
            }
            Spacer()
            Divider()
            Label(model.serviceTitle, systemImage: model.serviceSymbol).font(.callout.weight(.medium))
                .foregroundStyle(.secondary).padding(.horizontal, 6).padding(.top, 10)
        }.padding(.horizontal, 12).padding(.vertical, 20).frame(width: 172).background(.regularMaterial)
    }

    private var footer: some View {
        let error = failure.isEmpty ? issue : failure
        return HStack {
            Text(error ?? (saving ? "Guardando…" : dirty ? "Hay cambios sin guardar" : "Sin cambios pendientes"))
                .foregroundStyle(error == nil ? Color.secondary : .red).font(.callout).lineLimit(2)
                .help(error ?? "")
            Spacer()
            Button("Revertir") { draft = model.configuration; failure = "" }.disabled(!dirty || saving)
            Button("Guardar") {
                saving = true
                model.savingSettings = true
                model.apply(draft) { error in
                    saving = false
                    model.savingSettings = false
                    failure = error?.localizedDescription ?? ""
                }
            }.keyboardShortcut("s", modifiers: .command).buttonStyle(.borderedProminent)
                .disabled(!dirty || issue != nil || saving || model.pauseChanging)
        }.padding(.horizontal, 20).frame(minHeight: 54)
    }

    @ViewBuilder private var general: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: model.serviceSymbol).font(.title).foregroundStyle(model.serviceColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.serviceTitle).font(.headline)
                    Text(model.paused ? "Las ventanas y los gestos están en pausa." : model.message).lineLimit(3).help(model.message)
                        .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                Button(model.paused ? "Reanudar" : "Pausar") { model.setPaused(!model.paused) }.disabled(model.pauseChanging)
            }.padding(.vertical, 5)
            Toggle("Abrir AeroGrid al iniciar sesión", isOn: Binding(get: { model.loginEnabled }, set: { enabled in
                do { try model.setLogin(enabled); failure = "" } catch { failure = error.localizedDescription }
            }))
        }
        Section("Accesibilidad") {
            statusRow("AeroGrid", detail: "Reconoce los gestos del trackpad.", ready: model.inputReady)
            statusRow("AeroGrid Backend", detail: "Organiza las ventanas de tus apps.", ready: model.backendReady)
            if !model.paused && (!model.inputReady || !model.backendReady) {
                Text("Activá ambas apps en Ajustes del Sistema → Privacidad y seguridad → Accesibilidad. Si falta alguna, agregala desde ~/Applications. Después elegí Recuperar.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Abrir Accesibilidad…") { model.requestPermission() }
                Button("Recuperar") { model.recover() }.disabled(model.pauseChanging || model.paused)
            }
        }
        Section("Primeros pasos") {
            guide("cursorarrow.click", "Abrí el mapa", "Hacé clic en el ícono de la barra de menús. Con clic derecho abrís los controles.")
            guide("hand.draw", "Deslizá para navegar", "Con la configuración inicial, usá tres dedos para una pantalla o cuatro para todas. Mantené el contacto para explorar y soltá para ir.")
        }
    }

    private func statusRow(_ name: String, detail: String, ready: Bool) -> some View {
        HStack {
            VStack(alignment: .leading) { Text(name); Text(detail).font(.caption).foregroundStyle(.secondary) }
            Spacer()
            Label(model.paused ? "En pausa" : ready ? "Listo" : "Revisar", systemImage: model.paused ? "pause.circle" : ready ? "checkmark.circle.fill" : "exclamationmark.triangle")
                .foregroundStyle(model.paused ? Color.secondary : ready ? .green : .orange)
        }
    }

    private func guide(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.tint).font(.title3).frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.vertical, 3)
    }

    @ViewBuilder private var spaces: some View {
        Section("Organizador · cambios inmediatos") {
            Toggle("Abrir al detener el puntero en el centro del borde superior", isOn: $openOnHover)
            if openOnHover {
                Picker("Tiempo de espera", selection: $delay) {
                    Text("Breve · 0,3 s").tag(0.3)
                    Text("Normal · 0,55 s").tag(OverviewPreferences.defaultDelay)
                    Text("Largo · 1 s").tag(1.0)
                }
            }
            PreviewSettings(preferences: model.previewPreferences)
            Button("Abrir organizador") { model.showOverview?() }.disabled(model.paused || model.pauseChanging)
        }
        Section("Pantallas") {
            Picker("Al iniciar un gesto, usar", selection: $draft.targeting) {
                Text("Pantalla del puntero").tag(Targeting.pointer)
                Text("Pantalla de la app activa").tag(Targeting.focused)
            }
            ForEach(Array(Set(draft.grids.map(\.displayRole))).sorted(), id: \.self) { role in
                let displays = model.desktop?.displays ?? []
                let selected = draft.displayAssignments[role] ?? ""
                Picker(role == "builtin" ? "Integrada" : role == "external" ? "Externa" : role,
                       selection: Binding(get: { draft.displayAssignments[role] ?? "" },
                                          set: { draft.displayAssignments[role] = $0.isEmpty ? nil : $0 })) {
                    Text("Automática").tag("")
                    if !selected.isEmpty && !displays.contains(where: { $0.id == selected }) {
                        Text("Pantalla desconectada").tag(selected)
                    }
                    ForEach(displays, id: \.id) { Text($0.name).tag($0.id) }
                }
            }
        }
        Section("Cómo organizar") {
            guide("pin", "Dejar una ventana flotante", "Con clic derecho en el mapa, elegí Flotante para moverla libremente. Flotante por encima muestra una vista en vivo si otra app la tapa. Requiere Grabación de pantalla. Dejá el puntero encima un instante para activar la ventana y usarla.")
            guide("magnifyingglass", "Buscar una ventana", "Con el mapa abierto, usá ⌘F y escribí el nombre de la app, de la ventana o del espacio. Para darle un nombre a un espacio, elegí Renombrar en su menú.")
            guide("keyboard", "Recorrer el mapa", "Usá las flechas y presioná Return para abrir. Con ⌫ podés eliminar un espacio vacío seleccionado. ⌘Z deshace el último cambio.")
            guide("plus", "Crear un espacio", "Al arrastrar una app al +, el espacio se retira cuando movés la última ventana. Para conservarlo, usá el menú de la tarjeta o crealo con un clic en +.")
            guide("rectangle.split.2x1", "Dividir o apilar", "Arrastrá una app al borde de otra para dividir el espacio o al centro para apilarlas.")
            guide("arrow.up.and.down.and.arrow.left.and.right", "Mover un espacio", "Arrastrá su encabezado. Soltalo sobre un borde para insertarlo o en el centro para intercambiar posiciones.")
            guide("display.2", "Desconectar una pantalla", "Los grupos se separan en espacios vecinos y las pilas se conservan. Al reconectar, se reúnen los grupos que no hayas modificado.")
        }
    }

    @ViewBuilder private var gestures: some View {
        Section {
            Toggle("Probar gestos sin cambiar de espacio", isOn: $model.testingGestures).disabled(model.paused || !model.inputReady)
            if model.testingGestures {
                Text(model.gestureMessage).font(.callout).textSelection(.enabled)
                Text("La prueba usa la configuración guardada y termina al salir de esta sección.").foregroundStyle(.secondary)
            }
            LabeledContent("Distancia mínima") {
                Slider(value: $draft.threshold, in: min(0.02, draft.threshold)...max(0.15, draft.threshold))
                    .frame(maxWidth: 220).accessibilityLabel("Distancia mínima")
                Text(draft.threshold.formatted(.percent.precision(.fractionLength(1)))).monospacedDigit().frame(width: 58)
            }
            Toggle("Invertir direcciones", isOn: $draft.invert)
            Toggle("Saltar espacios vacíos al deslizar", isOn: Binding(
                get: { draft.skipEmptySpaces == true }, set: { draft.skipEmptySpaces = $0 ? true : nil }))
            Text("Deslizá para avanzar. Sin levantar los dedos, seguí moviéndolos para recorrer el mapa o volvé al origen para cancelar.").font(.callout).foregroundStyle(.secondary)
        }
        Section("Combinaciones") {
            GestureTable(bindings: $draft.bindings)
        }
        Section("Si macOS también responde") {
            Text("Revisá los gestos de Mission Control, Exposé y pantalla completa en Trackpad → Más gestos. Si usás tres dedos, revisá también el arrastre en Accesibilidad → Control del puntero.").foregroundStyle(.secondary)
            Button("Abrir ajustes del trackpad…") { model.openTrackpadSettings() }
        }
    }

    @ViewBuilder private var advanced: some View {
        Section("Configuración") {
            HStack {
                Button("Importar al borrador…") {
                    do { if let config = try model.importConfig() { draft = config } }
                    catch { failure = error.localizedDescription }
                }.disabled(dirty)
                Button("Exportar guardada…") {
                    do { try model.exportConfig(); failure = "" } catch { failure = error.localizedDescription }
                }
                Button("Editar JSON…") {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    do {
                        json = String(decoding: try encoder.encode(draft), as: UTF8.self)
                        jsonError = ""; editingJSON = true
                    } catch { failure = error.localizedDescription }
                }
            }
            TextField("CLI de AeroSpace", text: $draft.backendPath)
            Text("El mapa se administra desde el organizador. Importar o editar el borrador requiere guardar los cambios.").foregroundStyle(.secondary)
        }
        Section("Diagnóstico local · cambios inmediatos") {
            Toggle("Registrar ubicación de ventanas y espacios", isOn: Binding(get: { model.recordingLocalDiagnostics }, set: model.setLocalDiagnostics))
            Text("El historial queda en esta Mac. Al desactivarlo, se conservan los archivos existentes.").foregroundStyle(.secondary)
            Toggle("Grabar paquetes de gestos hasta reiniciar AeroGrid", isOn: $model.recordingGesturePackets)
                .disabled(!model.recordingLocalDiagnostics)
            Button("Abrir archivos locales") { NSWorkspace.shared.open(model.directory) }
        }
        if let revision = Bundle.main.object(forInfoDictionaryKey: "AeroGridRevision") as? String {
            LabeledContent("Revisión", value: String(revision.prefix(10))).textSelection(.enabled)
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Editar borrador").font(.headline)
            TextEditor(text: $json).font(.system(.body, design: .monospaced)).border(.secondary.opacity(0.3))
            if !jsonError.isEmpty { Text(jsonError).foregroundStyle(.red).lineLimit(3) }
            HStack {
                Spacer()
                Button("Cancelar") { editingJSON = false }.keyboardShortcut(.cancelAction)
                Button("Usar borrador") {
                    do {
                        let config = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
                        try config.validate()
                        draft = config; editingJSON = false
                    } catch { jsonError = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 640, height: 440)
    }
}

extension AppModel {
    var serviceTitle: String {
        if pauseChanging { return "Cambiando…" }
        if paused { return "En pausa" }
        if testingGestures { return "Probando gestos" }
        return backendReady && inputReady ? "Activo" : "Revisar estado"
    }
    var serviceSymbol: String {
        if paused || pauseChanging { return "pause.circle.fill" }
        if testingGestures { return "hand.draw" }
        return backendReady && inputReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
    }
    var serviceColor: Color { paused || pauseChanging ? .secondary : backendReady && inputReady ? .green : .orange }
}
