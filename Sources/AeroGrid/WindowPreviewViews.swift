import SwiftUI
import GridCore

struct PreviewControls: View {
    let preferences: PreviewPreferences
    let session: PreviewSession
    let refresh: () -> Void

    var body: some View {
        Menu {
            if preferences.active {
                Button("Actualizar vistas previas", action: refresh)
                Button("Mostrar solo íconos") { preferences.setEnabled(false) }
            } else if preferences.enabled {
                Text("Falta el permiso de Grabación de pantalla")
                Button("Abrir Privacidad y seguridad…") { preferences.openPrivacySettings() }
                Button("Volver a comprobar") { preferences.refresh() }
                Button("Mostrar solo íconos") { preferences.setEnabled(false) }
            } else {
                Text("Miniaturas en memoria hasta 15 s al cerrar")
                Button("Activar vistas previas…") { preferences.setEnabled(true) }
            }
        } label: {
            Image(systemName: preferences.active ? "eye.fill" : "eye")
                .foregroundStyle(preferences.active ? Color.accentColor : .primary)
                .frame(width: 24, height: 26).contentShape(Rectangle())
                .overlay(alignment: .topTrailing) {
                    if (preferences.enabled && !preferences.authorized) || session.unavailable {
                        Circle().fill(.orange).frame(width: 6, height: 6)
                    }
                }
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Vistas previas de ventanas")
            .toolbarTip(session.unavailable ? "Reintentar vistas previas" : "Vistas previas de ventanas")
    }
}

struct PreviewSettings: View {
    let preferences: PreviewPreferences
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsSwitch(symbol: "photo.on.rectangle", title: "Mostrar el contenido de las ventanas",
                           detail: "El mapa y el buscador usan el permiso de Grabación de pantalla.",
                           isOn: Binding(get: { preferences.enabled }, set: { preferences.setEnabled($0) }))
            if preferences.enabled && !preferences.authorized {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Autorizá AeroGrid en Privacidad y seguridad → Grabación de pantalla y audio del sistema. Si macOS lo pide, cerrá y volvé a abrir AeroGrid.")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Abrir Privacidad y seguridad…") { preferences.openPrivacySettings() }
                        Button("Volver a comprobar") { preferences.refresh() }
                    }
                }.padding(.horizontal, 16).padding(.bottom, 12)
            } else if preferences.active {
                SettingsDivider()
                SettingsSwitch(symbol: "clock.arrow.circlepath", title: "Reutilizar miniaturas durante 15 segundos",
                               detail: preferences.reuseThumbnails ? "El mapa se abre más rápido. Las imágenes quedan solo en memoria." : "Las imágenes se descartan al cerrar el panel.",
                               isOn: Binding(get: { preferences.reuseThumbnails }, set: { preferences.reuseThumbnails = $0 }))
            }
        }
        .onAppear { preferences.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            preferences.refresh()
        }
    }
}

struct PreviewRequest: Equatable {
    var windows: [WindowIdentity]
    var enlarged = false
    var revision = 0

    @MainActor init(model: AppModel, displays: [Display], revision: Int = 0) {
        self.revision = revision
        guard model.previewPreferences.active, !model.paused, model.backendReady else { windows = []; return }
        if let search = model.organizerSearch {
            enlarged = true
            windows = search.current(in: search.results(in: model))?.window.map { [$0.identity] } ?? []
        } else {
            let spaces = displays.flatMap { model.boardSpaces($0) }
            let priority = Set(displays.compactMap { model.currentSpace(on: $0)?.id })
            let sorted = spaces.filter { priority.contains($0.id) } + spaces.filter { !priority.contains($0.id) }
            windows = sorted.flatMap { model.windows(in: $0).map(\.identity) }
        }
    }
}

extension View {
    func windowPreviews(_ session: PreviewSession, model: AppModel, request: PreviewRequest) -> some View {
        environment(session)
            .onAppear { model.previewPreferences.refresh() }
            .task(id: request) {
                await session.load(request.windows, enlarged: request.enlarged,
                                   permission: model.previewPreferences, revision: request.revision, discover: model.previewSource)
            }
            .onDisappear { session.clear() }
    }
}

/// Keep the whole window visible even in a tall split or an unusually wide tile.
struct WindowThumbnail<Placeholder: View>: View {
    @Environment(PreviewSession.self) private var previews: PreviewSession?
    let window: WindowInfo
    let size: CGSize
    @ViewBuilder var placeholder: () -> Placeholder

    var body: some View {
        if let image = previews?.images[window.identity] {
            let side = max(0, min(22, min(size.width, size.height) * 0.32))
            Image(decorative: image, scale: 1).resizable().scaledToFit()
                .frame(width: max(0, size.width), height: max(0, size.height))
                .background(.black.opacity(0.08))
                .overlay(alignment: .bottomLeading) {
                    if side >= 12 {
                        Image(nsImage: ApplicationIcon.image(window)).resizable().scaledToFit()
                            .frame(width: side, height: side).shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                            .padding(3)
                    }
                }
        } else { placeholder() }
    }
}

struct SearchWindowPreview: View {
    @Environment(PreviewSession.self) private var previews: PreviewSession?
    let selection: OrganizerSearch.Result?
    let open: (OrganizerSearch.Result) -> Void

    var body: some View {
        VStack(spacing: 8) {
            if let selection, let window = selection.window {
                Button { open(selection) } label: {
                    Group {
                        if let image = previews?.images[window.identity] {
                            Image(decorative: image, scale: 1).resizable().scaledToFit()
                        } else if previews?.loading == true {
                            ProgressView().controlSize(.small)
                        } else {
                            VStack(spacing: 8) {
                                Image(nsImage: ApplicationIcon.image(window)).resizable().frame(width: 48, height: 48)
                                Text("Vista previa no disponible").font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Abrir \(window.appName)")
                Text(window.title.isEmpty ? window.appName : window.title)
                    .font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
            } else {
                Label(selection == nil ? "Elegí una ventana" : "Espacio vacío", systemImage: "rectangle.dashed").foregroundStyle(.secondary)
            }
        }.padding(10).frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary, in: MapPresentation.tile)
    }
}
