import SwiftUI
import GridCore

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var draft: Configuration
    @State private var page: SettingsPage
    @State private var hoverPage: SettingsPage?
    @State private var failure = ""
    @State private var saving = false
    @State private var editingJSON = false
    @State private var json = ""
    @State private var jsonError = ""

    init(model: AppModel, page: SettingsPage = .general) {
        self.model = model
        _draft = State(initialValue: model.configuration)
        _page = State(initialValue: page)
    }

    private var dirty: Bool { draft != model.configuration }
    private var issue: String? {
        if draft.grids != model.configuration.grids { return "El archivo usa otro mapa. Organizá los espacios desde el panel." }
        return GestureOptions.issue(draft)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                header
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        switch page {
                        case .general:
                            GeneralSettings(model: model, failure: $failure, open: { page = $0 })
                        case .spaces:
                            SpaceSettings(model: model, draft: $draft)
                        case .gestures:
                            GestureSettings(model: model, draft: $draft)
                        case .advanced:
                            AdvancedSettings(model: model, draft: $draft, failure: $failure, edit: beginEditing)
                        case .guide:
                            SettingsGuide()
                        }
                    }
                    .frame(maxWidth: 820, alignment: .leading).padding(.horizontal, 26).padding(.bottom, 24)
                    .frame(maxWidth: .infinity)
                }.id(page).disabled(saving)
                if dirty || saving || !failure.isEmpty { footer }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 820, idealWidth: 900, minHeight: 480, idealHeight: 640)
        .onChange(of: dirty) { model.settingsDirty = dirty }
        .onChange(of: draft) {
            failure = ""
            if model.testingGestures { model.testGestures(using: draft) }
        }
        .onChange(of: page) { stopTesting() }
        .onDisappear { stopTesting() }
        .sheet(isPresented: $editingJSON) { editor }
    }

    private func stopTesting() {
        if model.testingGestures { model.testingGestures = false }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                let testing = page == .gestures && model.testingGestures
                Text(testing ? "Probando gestos" : page.title)
                    .font(.system(size: 24, weight: .bold)).accessibilityAddTraits(.isHeader)
                if testing {
                    GestureTestResult(reading: model.gestureReading, draft: draft, displays: model.desktop?.displays ?? [])
                } else {
                    Text(page.subtitle).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if page == .gestures {
                Button {
                    if model.testingGestures { stopTesting() } else { model.testGestures(using: draft) }
                } label: {
                    Label(model.testingGestures ? "Finalizar prueba" : "Probar gestos",
                          systemImage: model.testingGestures ? "stop.fill" : "play.fill")
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(!model.inputReady || model.paused || model.pauseChanging || saving)
                .help(model.testingGestures ? "Volver a usar los gestos guardados" : "Probá el borrador sin cambiar de espacio ni de ventana")
            } else if page == .spaces || page == .guide {
                Button { model.showOverview?() } label: { Label("Abrir mapa", systemImage: "square.grid.3x3") }
                    .controlSize(.large).disabled(model.paused || model.pauseChanging || !model.backendReady)
            }
        }
        .frame(maxWidth: 820, alignment: .leading).padding(.horizontal, 26).padding(.vertical, 22)
        .frame(maxWidth: .infinity)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: "square.grid.3x3.fill").font(.system(size: 19, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 36, height: 36).background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                Text("AeroGrid").font(.system(size: 17, weight: .bold))
            }.padding(.leading, 7).padding(.bottom, 20)
            ForEach(SettingsPage.allCases, id: \.self) { item in
                if item == .guide { Divider().padding(.vertical, 10).padding(.horizontal, 6) }
                let selected = page == item
                Button { page = item } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.symbol).font(.system(size: 15, weight: .medium)).frame(width: 20)
                            .foregroundStyle(selected ? Color.accentColor : .secondary)
                        Text(item.title).fontWeight(selected ? .semibold : .medium)
                        Spacer(minLength: 2)
                    }
                    .padding(.horizontal, 10).frame(height: 36)
                    .background(selected ? Color.accentColor.opacity(0.15) : Color.primary.opacity(hoverPage == item ? 0.055 : 0),
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).onHover { inside in hoverPage = inside ? item : nil }
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 12)
            Divider().padding(.horizontal, 6)
            Button { page = .general } label: {
                HStack(spacing: 8) {
                    Circle().fill(model.serviceColor).frame(width: 7, height: 7)
                    Text(model.serviceTitle).font(.callout.weight(.medium)).lineLimit(2)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.horizontal, 10).padding(.vertical, 10)
                .help("Ver el estado de AeroGrid")
        }
        .padding(.horizontal, 12).padding(.top, 23).padding(.bottom, 10)
        .frame(width: 186).background(.regularMaterial)
    }

    private var footer: some View {
        let error = failure.isEmpty ? issue : failure
        return VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                if saving { ProgressView().controlSize(.small) }
                else {
                    Image(systemName: error != nil ? "exclamationmark.triangle.fill" : "circle.fill")
                        .foregroundStyle(error == nil ? Color.accentColor : .orange)
                        .font(error == nil ? .system(size: 7) : .body)
                }
                Text(error ?? (saving ? "Guardando…" : "Cambios sin guardar"))
                    .font(.callout).lineLimit(3).help(error ?? "Guardá con ⌘S o descartá el borrador")
                Spacer(minLength: 0)
                if dirty || saving {
                    Button("Revertir") { draft = model.configuration; failure = "" }.disabled(saving)
                    Button("Guardar") {
                        stopTesting()
                        saving = true
                        model.savingSettings = true
                        model.apply(draft) { error in
                            saving = false
                            model.savingSettings = false
                            failure = error?.localizedDescription ?? ""
                        }
                    }.keyboardShortcut("s", modifiers: .command).buttonStyle(.borderedProminent)
                        .disabled(!dirty || issue != nil || saving || model.pauseChanging)
                } else {
                    Button("Cerrar aviso") { failure = "" }
                }
            }.padding(.horizontal, 24).frame(minHeight: 54)
        }.background(.regularMaterial)
    }

    private func beginEditing() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            json = String(decoding: try encoder.encode(draft), as: UTF8.self)
            jsonError = ""
            editingJSON = true
        } catch { failure = error.localizedDescription }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Editar configuración").font(.title2.bold())
            Text("Validá el JSON y revisá los cambios en Ajustes antes de guardarlos.")
                .foregroundStyle(.secondary)
            TextEditor(text: $json)
                .font(.system(.body, design: .monospaced)).disableAutocorrection(true)
                .scrollContentBackground(.hidden).padding(10)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.12)))
                .accessibilityLabel("Configuración en JSON")
                .onChange(of: json) { jsonError = "" }
            if !jsonError.isEmpty {
                Label(jsonError, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).lineLimit(3).help(jsonError).textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button("Cancelar") { editingJSON = false }.keyboardShortcut(.cancelAction)
                Button("Validar y usar borrador") {
                    do {
                        let config = try JSONDecoder().decode(Configuration.self, from: Data(json.utf8))
                        if let issue = GestureOptions.issue(config) { jsonError = issue; return }
                        guard config.grids == model.configuration.grids else {
                            jsonError = "Este JSON usa otro mapa. Organizá los espacios desde el panel."
                            return
                        }
                        draft = config
                        editingJSON = false
                    } catch is DecodingError {
                        jsonError = "Revisá la sintaxis del JSON y los campos de la configuración."
                    } catch { jsonError = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 670, height: 470)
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
    var serviceColor: Color {
        if paused || pauseChanging { return .secondary }
        if testingGestures { return .accentColor }
        return backendReady && inputReady ? .green : .orange
    }
}
