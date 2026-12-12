import SwiftUI
import GridCore

struct GeneralSettings: View {
    @ObservedObject var model: AppModel
    @Binding var failure: String
    let open: (SettingsPage) -> Void

    var body: some View {
        SettingsCard {
            HStack(spacing: 14) {
                Image(systemName: model.serviceSymbol).font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(model.serviceColor).frame(width: 44, height: 44)
                    .background(model.serviceColor.opacity(0.12), in: Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.serviceTitle).font(.title3.weight(.semibold))
                    Text(model.paused ? "Las ventanas y los gestos están en pausa." : model.message)
                        .font(.callout).foregroundStyle(.secondary).lineLimit(3)
                        .textSelection(.enabled).help(model.message)
                }
                Spacer()
                Button { model.setPaused(!model.paused) } label: {
                    Label(model.paused ? "Reanudar" : "Pausar", systemImage: model.paused ? "play.fill" : "pause.fill")
                }.disabled(model.pauseChanging)
            }.padding(16)
            Divider()
            SettingsSwitch(symbol: "power", title: "Abrir AeroGrid al iniciar sesión",
                           isOn: Binding(get: { model.loginEnabled }, set: { enabled in
                do { try model.setLogin(enabled); failure = "" } catch { failure = error.localizedDescription }
            }))
        }
        SettingsSection(title: "Accesibilidad") {
            status("hand.draw", "AeroGrid", "Reconoce los gestos del trackpad.", ready: model.inputReady)
            SettingsDivider()
            status("macwindow.on.rectangle", "AeroGrid Backend", "Organiza las ventanas de tus apps.", ready: model.backendReady)
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                if !model.paused && (!model.inputReady || !model.backendReady) {
                    Text("Activá ambas apps en Privacidad y seguridad → Accesibilidad. Si falta alguna, agregala desde ~/Applications. Después elegí Recuperar.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("Abrir Accesibilidad…") { model.requestPermission() }
                    Spacer()
                    Button { model.recover() } label: { Label("Recuperar", systemImage: "arrow.clockwise") }
                        .disabled(model.pauseChanging || model.paused)
                        .help("Volver a conectar los gestos y el motor de ventanas")
                }
            }.padding(.horizontal, 16).padding(.vertical, 12)
        }
        VStack(alignment: .leading, spacing: 8) {
            Text("Accesos rápidos").font(.headline)
            HStack(spacing: 12) {
                SettingsShortcut(symbol: "square.grid.3x3", title: "Abrir mapa", detail: "Organizá tus espacios") {
                    model.showOverview?()
                }.disabled(model.paused || model.pauseChanging || !model.backendReady)
                SettingsShortcut(symbol: "hand.draw", title: "Configurar gestos", detail: "Elegí y probá los atajos") {
                    open(.gestures)
                }
            }
        }
    }

    private func status(_ symbol: String, _ name: String, _ detail: String, ready: Bool) -> some View {
        SettingsRow(symbol: symbol, title: name, detail: detail) {
            Label(model.paused ? "En pausa" : ready ? "Listo" : "Revisar",
                  systemImage: model.paused ? "pause.circle" : ready ? "checkmark.circle.fill" : "exclamationmark.triangle")
                .font(.callout.weight(.medium))
                .foregroundStyle(model.paused ? Color.secondary : ready ? .green : .orange)
        }
    }
}

struct SpaceSettings: View {
    @ObservedObject var model: AppModel
    @Binding var draft: Configuration
    @AppStorage(OverviewPreferences.hover) private var openOnHover = true
    @AppStorage(OverviewPreferences.delay) private var delay = OverviewPreferences.defaultDelay

    var body: some View {
        SettingsSection(title: "Acceso al mapa", immediate: true) {
            SettingsSwitch(symbol: "menubar.arrow.up.rectangle", title: "Abrir con el puntero",
                           detail: "Detenelo en el centro del borde superior de la pantalla.", isOn: $openOnHover)
            if openOnHover {
                SettingsDivider()
                SettingsRow(symbol: "timer", title: "Tiempo de espera") {
                    Picker("Tiempo de espera", selection: $delay) {
                        Text("0,3 s").tag(0.3)
                        Text("0,55 s").tag(OverviewPreferences.defaultDelay)
                        Text("1 s").tag(1.0)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 210, alignment: .trailing)
                }
            }
        }
        SettingsSection(title: "Vistas previas", immediate: true) {
            PreviewSettings(preferences: model.previewPreferences)
        }
        SettingsSection(title: "Pantallas") {
            SettingsRow(symbol: "cursorarrow.motionlines", title: "Pantalla activa",
                        detail: draft.targeting == .pointer ? "La que tiene el puntero al iniciar el gesto." : "La que contiene la ventana con foco.") {
                Picker("Pantalla activa", selection: $draft.targeting) {
                    Text("Puntero").tag(Targeting.pointer)
                    Text("Ventana activa").tag(Targeting.focused)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 210)
            }
            ForEach(Array(Set(draft.grids.map(\.displayRole))).sorted(), id: \.self) { role in
                SettingsDivider()
                displayRow(role)
            }
        }
    }

    private func displayRow(_ role: String) -> some View {
        let displays = model.desktop?.displays ?? []
        let selected = draft.displayAssignments[role] ?? ""
        let title = role == "builtin" ? "Integrada" : role == "external" ? "Externa" : role
        let owners = displays.filter { selected.isEmpty ? draft.role(of: $0) == role : $0.id == selected }
        let summary = owners.map { display in
            let count = model.boardSpaces(display).count
            return "\(display.builtin ? "MacBook" : display.name) · \(count == 1 ? "1 espacio" : "\(count) espacios")"
        }
        return SettingsRow(symbol: role == "builtin" ? "laptopcomputer" : "display", title: title,
                           detail: summary.isEmpty ? "Sin pantalla conectada" : summary.joined(separator: "\n")) {
            Picker(title, selection: Binding(get: { draft.displayAssignments[role] ?? "" },
                                             set: { draft.displayAssignments[role] = $0.isEmpty ? nil : $0 })) {
                Text("Automática").tag("")
                if !selected.isEmpty && owners.isEmpty { Text("Pantalla desconectada").tag(selected) }
                ForEach(displays, id: \.id) { display in
                    let duplicate = displays.filter { $0.name == display.name }.count > 1
                    Text(duplicate ? "\(display.name) · \(display.monitor)" : display.name).tag(display.id)
                }
            }.labelsHidden().frame(width: 210, alignment: .trailing)
        }
    }
}

struct AdvancedSettings: View {
    @ObservedObject var model: AppModel
    @Binding var draft: Configuration
    @Binding var failure: String
    let edit: () -> Void

    var body: some View {
        SettingsSection(title: "Configuración") {
            SettingsRow(symbol: "doc.on.doc", title: "Copia de los ajustes",
                        detail: "Importá a un borrador o exportá la configuración guardada.") {
                HStack {
                    Button("Importar…") {
                        do { if let config = try model.importConfig() { draft = config; failure = "" } }
                        catch { failure = error.localizedDescription }
                    }
                    .disabled(draft != model.configuration)
                    .help(draft != model.configuration ? "Guardá o revertí el borrador antes de importar." : "Importar al borrador")
                    Button("Exportar…") {
                        do { try model.exportConfig(); failure = "" } catch { failure = error.localizedDescription }
                    }
                }
            }
            SettingsDivider()
            SettingsRow(symbol: "curlybraces", title: "Editor de configuración",
                        detail: "Para mover espacios o ventanas, usá el mapa.") {
                Button("Editar JSON…", action: edit)
            }
            SettingsDivider()
            VStack(alignment: .leading, spacing: 8) {
                Label("Ruta del motor de AeroSpace", systemImage: "terminal").fontWeight(.medium)
                TextField("Ruta del ejecutable", text: $draft.backendPath)
                    .font(.system(.callout, design: .monospaced)).textFieldStyle(.roundedBorder)
                    .help(draft.backendPath)
            }.padding(.horizontal, 16).padding(.vertical, 13)
        }

        SettingsSection(title: "Diagnóstico local", immediate: true) {
            SettingsSwitch(symbol: "waveform.path.ecg", title: "Registrar ventanas y espacios",
                           detail: "El historial queda en esta Mac. Desactivarlo conserva los archivos existentes.",
                           isOn: Binding(get: { model.recordingLocalDiagnostics }, set: model.setLocalDiagnostics))
            SettingsDivider()
            SettingsSwitch(symbol: "hand.draw", title: "Registrar datos de gestos",
                           detail: model.recordingLocalDiagnostics ? "Se detiene cuando reiniciás AeroGrid." : "Primero activá el registro de ventanas y espacios.",
                           isOn: $model.recordingGesturePackets).disabled(!model.recordingLocalDiagnostics)
            SettingsDivider()
            SettingsRow(symbol: "folder", title: "Archivos locales") {
                Button("Abrir carpeta") { NSWorkspace.shared.open(model.directory) }
            }
        }
        if let revision = Bundle.main.object(forInfoDictionaryKey: "AeroGridRevision") as? String {
            Text("AeroGrid · Revisión \(revision.prefix(10))").font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }
}
