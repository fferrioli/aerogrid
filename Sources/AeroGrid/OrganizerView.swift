import AppKit
import SwiftUI
import GridCore

struct OverviewView: View {
    @ObservedObject var model: AppModel
    @State private var previews = PreviewSession()
    @State private var previewRevision = 0
    @State private var displayID: String
    @State private var movingSpace: String?
    @State private var savingSetup = false
    @State private var renamingSetup: String?
    @State private var setupName = ""
    @State private var renamingSpace: String?
    @State private var spaceName = ""
    @State private var mergingSpace: String?
    @State private var movingWindow: WindowIdentity?
    @State private var detail: Space?
    init(model: AppModel) {
        self.model = model
        let displays = model.desktop?.displays ?? []
        let target = displays.first { $0.id == model.targetDisplay() } ?? displays.first
        _displayID = State(initialValue:target?.id ?? "")
    }
    private var displays: [Display] {
        let all = model.desktop?.displays ?? []
        return displayID == "all" ? all : all.filter { $0.id == displayID }
    }
    private var choosing: Bool { movingSpace != nil || movingWindow != nil || mergingSpace != nil }
    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.grid.3x3.fill").foregroundStyle(.tint).font(.title3)
            Text("Tus espacios").font(.headline).lineLimit(1).fixedSize()
            if (model.desktop?.displays.count ?? 0) > 1 {
                Divider().frame(height: 16)
                Menu {
                    ForEach(model.desktop?.displays ?? [], id: \.id) { display in
                        Button(display.builtin ? "MacBook" : display.name) { displayID = display.id }
                    }
                    Divider()
                    Button("Todas las pantallas") { displayID = "all" }
                } label: {
                    Text(displayID == "all" ? "Todas las pantallas" : displays.first.map { $0.builtin ? "MacBook" : $0.name } ?? "Pantalla")
                        .lineLimit(1).truncationMode(.middle)
                }.menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 190, alignment: .leading)
            }
            Spacer(minLength: 0)
            PreviewControls(preferences: model.previewPreferences, session: previews) { previewRevision += 1 }
            Button { model.beginSearch() } label: { Label("Buscar", systemImage: "magnifyingglass").frame(width: 24, height: 26) }
                .help("Buscar apps, ventanas y espacios (⌘F)").keyboardShortcut("f", modifiers: .command).disabled(choosing)
            Menu {
                ForEach(model.setups, id: \.id) { setup in
                    Menu(setup.name) {
                        Button("Aplicar") { model.applySetup(id: setup.id) }
                        Button("Renombrar…") { renamingSetup = setup.id; setupName = setup.name }
                        Button("Borrar", role: .destructive) { model.deleteSetup(id: setup.id) }
                    }
                }
                if !model.setups.isEmpty { Divider() }
                Button("Guardar setup actual…") { savingSetup = true; setupName = "" }
            } label: { Image(systemName:"rectangle.stack").frame(width:28,height:26).contentShape(Rectangle()) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Setups: guardá esta organización con un nombre y volvé a ella cuando quieras")
                .disabled(choosing).accessibilityLabel("Setups")
            Button { model.restorePlaces() } label: { Image(systemName:"square.grid.2x2").frame(width:28,height:26).contentShape(Rectangle()) }
                .disabled(choosing || model.state.dynamicMap?.placeTemplates?.isEmpty != false).accessibilityLabel("Restaurar lugares").help("Restaurar lugares: devuelve cada app a su espacio guardado")
            Button { model.undoOrganization() } label: { Label("Deshacer", systemImage: "arrow.uturn.backward").frame(width: 24, height: 26).contentShape(Rectangle()) }
                .disabled(choosing || model.state.dynamicMap?.undo.isEmpty != false)
                .keyboardShortcut("z", modifiers: .command).help("Deshacer organización")
            if model.showSettings != nil {
                Button { model.showSettings?() } label: { Label("Ajustes", systemImage: "gearshape").frame(width: 24, height: 26).contentShape(Rectangle()) }
                    .help("Ajustes de AeroGrid").keyboardShortcut(",", modifiers: .command)
            }
            Button { model.closeOverview?(true) } label: { Label("Cerrar", systemImage: "xmark").frame(width: 24, height: 26).contentShape(Rectangle()) }.help("Cerrar")
        }.labelStyle(.iconOnly).buttonStyle(.borderless).controlSize(.regular).frame(height: 32)
    }

    @ViewBuilder private var footer: some View {
        HStack(spacing: 8) {
            if choosing {
                Text(mergingSpace != nil ? "Elegí otro espacio para ver la fusión." : "Elegí otro espacio o un + en el mapa.")
                    .font(.callout.weight(.medium))
                Spacer()
                Button("Cancelar") { cancelSelection() }.keyboardShortcut(.cancelAction)
            } else if !model.backendReady || displays.isEmpty {
                Text(model.message).lineLimit(2).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Recuperar") { model.recover() }
            } else {
                if let error = model.organizationError {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).lineLimit(2).help(error)
                    Button { model.organizationError = nil } label: { Label("Descartar aviso", systemImage: "xmark") }.labelStyle(.iconOnly)
                } else if model.organizingDrag {
                    Label("Soltá en un borde para dividir o insertar.", systemImage: "hand.draw").foregroundStyle(.secondary).lineLimit(2)
                } else if let id = model.keyboardSpaceID, let space = model.spaces.first(where: { $0.id == id }) {
                    let empty = space.nativeWindow == nil && model.windows(in: space).isEmpty
                    Label(empty ? "↩ Abrir   ·   ⌫ Eliminar" : "↩ Abrir   ·   Esc Cerrar", systemImage: "keyboard").foregroundStyle(.secondary)
                } else if let notice = model.removalNotice {
                    Text(notice).foregroundStyle(.secondary).lineLimit(2)
                    Button("Deshacer") { model.undoOrganization() }.buttonStyle(.link).fixedSize()
                } else {
                    ViewThatFits(in: .horizontal) {
                        Text("Arrastrá para organizar   ·   ↑ ↓ ← →  Recorrer   ·   ↩ Abrir")
                        Text("↑ ↓ ← →  Recorrer   ·   ↩ Abrir")
                        Text("Flechas para recorrer")
                    }.foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if displays.count > 1 {
                    Menu("Nuevo espacio") {
                        ForEach(displays, id: \.id) { display in
                            Button(display.builtin ? "MacBook" : display.name) { model.createSpace(displayID: display.id) }
                        }
                    }.fixedSize()
                } else if let display = displays.first {
                    Button { model.createSpace(displayID: display.id) } label: { Label("Nuevo espacio", systemImage: "plus") }
                        .buttonStyle(.borderedProminent).fixedSize()
                }
            }
        }.font(.callout).frame(height: 32)
    }

    var body: some View {
        Group {
            if let search = model.organizerSearch { OrganizerSearchView(model: model, search: search) }
            else { board }
        }
        .windowPreviews(previews, model: model, request: PreviewRequest(model: model, displays: displays, revision: previewRevision))
        .onAppear { model.resizeOverview?(preferredSize) }
        .onChange(of: preferredSize) { model.resizeOverview?(preferredSize) }
    }

    private var board: some View {
        VStack(spacing: 6) {
            header
            .alert("Nombre del espacio", isPresented: Binding(get: { renamingSpace != nil }, set: { if !$0 { renamingSpace = nil } })) {
                TextField("Nombre", text: $spaceName)
                Button("Guardar") {
                    if let id = renamingSpace { model.renameSpace(id, name: spaceName) }
                }.disabled(!(1...120).contains(spaceName.trimmingCharacters(in: .whitespacesAndNewlines).count))
                Button("Cancelar", role: .cancel) {}
            } message: { Text("El espacio conservará su nombre y su lugar aunque quede vacío.") }
            .alert("Guardar setup", isPresented: $savingSetup) {
                TextField("Nombre", text: $setupName)
                Button("Guardar") { let name = setupName.trimmingCharacters(in: .whitespaces); if !name.isEmpty { model.saveSetup(name: name) } }
                Button("Cancelar", role: .cancel) {}
            } message: { Text("Guarda la ubicación de tus espacios y qué apps van en cada uno.") }
            .alert("Renombrar setup", isPresented: Binding(get: { renamingSetup != nil }, set: { if !$0 { renamingSetup = nil } })) {
                TextField("Nombre", text: $setupName)
                Button("Renombrar") { let name = setupName.trimmingCharacters(in: .whitespaces); if let id = renamingSetup, !name.isEmpty { model.renameSetup(id: id, name: name) } }
                Button("Cancelar", role: .cancel) {}
            }
            if !model.missingBundleIDs.isEmpty {
                HStack(spacing:8) {
                    Image(systemName:"app.dashed").foregroundStyle(.secondary)
                    Text(model.missingBundleIDs.count == 1 ? "Falta abrir una app del setup" : "Faltan abrir \(model.missingBundleIDs.count) apps del setup").font(.caption)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing:6) {
                            ForEach(model.missingBundleIDs, id: \.self) { bundle in
                                Button("Abrir \(model.appDisplayName(bundleID: bundle))") { model.openApp(bundleID: bundle) }.controlSize(.small)
                            }
                        }
                    }
                    Button { model.dismissMissingApps() } label: { Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.plain).help("Ocultar")
                }
                .padding(.horizontal,8).padding(.vertical,5)
                .background(RoundedRectangle(cornerRadius:6).fill(Color.secondary.opacity(0.1)))
            }
            Divider()
            if displays.isEmpty {
                ContentUnavailableView("Sin pantallas disponibles", systemImage: "display",
                                       description: Text("Revisá el servicio de ventanas en Ajustes."))
            } else {
                ScrollViewReader { proxy in
                    ScrollView([.horizontal,.vertical]) {
                        HStack(alignment:.top,spacing:20) {
                            ForEach(displays,id: \.id) { display in
                                VStack(alignment:.leading,spacing:8) {
                                    if displays.count > 1 { Label(display.builtin ? "MacBook" : display.name,systemImage:"display").font(.caption.weight(.medium)).foregroundStyle(.secondary) }
                                    SpatialBoardView(model:model,display:display,unit:MapPresentation.unit,editable:true,choosing:choosing,allowVacancies:mergingSpace == nil,
                                        open: { space, window in select(space, on: display, focusing: window) },
                                        menu: choosing ? nil : { space in AnyView(spaceMenu(space)) },
                                        vacancy: { row,column in
                                            if let movingSpace { model.setSpaceRect(movingSpace,SpaceRect(row:row,column:column,width:model.projectedSpaces.first { $0.id == movingSpace }?.rect.width ?? 1,height:model.projectedSpaces.first { $0.id == movingSpace }?.rect.height ?? 1),displayID:display.id) }
                                            else { model.createSpaceAt(row:row,column:column,moving:movingWindow,displayID:display.id) }
                                            cancelSelection()
                                        })
                                }
                            }
                        }.frame(minWidth: 374, alignment: .center)
                    }.scrollIndicators(.automatic)
                        .onChange(of: model.keyboardSpaceID) {
                            if let id = model.keyboardSpaceID { proxy.scrollTo(id, anchor: .center) }
                        }
                        .onChange(of: displayID, initial: true) {
                            model.keyboardSelection = nil
                            model.organizerDisplayID = displayID == "all" ? nil : displayID
                            if displays.count == 1, let display = displays.first, let current = model.currentSpace(on: display) {
                                proxy.scrollTo(current.id, anchor: .center)
                            }
                        }
                }
            }
            Divider()
            footer
        }.padding(.horizontal, 14).padding(.vertical, 10).frame(minWidth: 402, minHeight: 180)
            .background(MapGlass())
            .onAppear {
                if displays.isEmpty { displayID = model.targetDisplay() ?? model.desktop?.displays.first?.id ?? "" }
            }
            .onChange(of:model.desktop?.topology) {
                cancelSelection()
                let available = model.desktop?.displays ?? []
                displayID = available.first { $0.id == model.targetDisplay() }?.id ?? available.first?.id ?? ""
            }
            .onChange(of:isEditing) { model.editingOrganization = isEditing; model.keyboardSelection = nil }
            .onChange(of: model.projectedSpaces) {
                model.keyboardSelection = nil
                if let detail, !model.spaces.contains(where: { $0.id == detail.id && !$0.isDormant && $0.nativeWindow == nil }) {
                    self.detail = nil
                }
            }
            .onChange(of: model.organizingDrag) { if model.organizingDrag { model.keyboardSelection = nil } }
            .onChange(of:model.organizationWindowToMove) { if let window = model.organizationWindowToMove { cancelSelection(); movingWindow = window; model.organizationWindowToMove = nil } }
            .onDisappear { model.endDrag(); model.editingOrganization = false }
            .sheet(item:$detail) { space in LayoutEditorView(model:model,space:space,close:{ detail = nil }) }
            .sheet(item:$model.mergePreview) { MergePreviewView(model:model,preview:$0) }
            .sheet(item:$model.reunitePreview) { preview in
                VStack(spacing:16) {
                    Text("Reunir \(preview.name)").font(.headline)
                    MiniLayoutView(snapshot:preview.result,windows:preview.windows).frame(width:460,height:210)
                    Text("Se recupera la distribución original. Los espacios derivados se retiran.").font(.caption)
                    HStack { Button("Cancelar") { model.reunitePreview = nil }; Button("Reunir") { model.reunite(preview) } }
                }.padding(24)
            }
    }
    private var preferredSize: CGSize {
        if model.organizerSearch != nil { return model.previewPreferences.active ? MapPresentation.searchWithPreview : MapPresentation.searchSize }
        var size = MapPresentation.panelSize(displays: displays, model: model, editable: true)
        if !model.missingBundleIDs.isEmpty { size.height += 38 }
        return size
    }
    private var isEditing: Bool { renamingSpace != nil || savingSetup || renamingSetup != nil || detail != nil || choosing || model.mergePreview != nil || model.reunitePreview != nil }
    private func cancelSelection() { movingSpace = nil; movingWindow = nil; mergingSpace = nil }
    private func select(_ space: Space, on display: Display, focusing window: WindowIdentity?) {
        if let source = movingSpace { model.moveSpace(source,to:space.id); cancelSelection() }
        else if let window = movingWindow { model.moveWindow(window,to:space.id); cancelSelection() }
        else if let source = mergingSpace { model.prepareMerge(source,into:space.id); cancelSelection() }
        else { model.openSpace(space.id, displayID: display.id, focusing: window) }
    }
    private func spaceMenu(_ space: Space) -> some View {
        Group {
            Button { movingSpace = space.id } label: { Label("Mover espacio…", systemImage: "arrow.up.and.down.and.arrow.left.and.right") }
            if space.nativeWindow == nil {
                Button {
                    spaceName = space.automaticName == false ? space.name : ""
                    renamingSpace = space.id
                } label: { Label("Renombrar…", systemImage: "pencil") }
                if space.automaticName == false {
                    Button("Usar nombre automático") { model.useAutomaticName(space.id) }
                }
            }
            if space.createdForWindow == true {
                Button { model.keepSpace(space.id) } label: { Label("Conservar cuando quede vacío", systemImage: "pin") }
            }
            let members = model.windows(in: space).filter(\.canChangeMode)
            if space.nativeWindow == nil, !members.isEmpty {
                Menu {
                    if members.count == 1, let window = members.first {
                        WindowModeChoices(model: model, window: window)
                    } else {
                        ForEach(members) { window in
                            Menu { WindowModeChoices(model: model, window: window) } label: {
                                Label(window.menuName, systemImage: window.mode.symbol)
                            }
                        }
                    }
                } label: { Label("Modo de ventana", systemImage: "macwindow") }
            }
            if space.nativeWindow == nil { Button { detail = space } label: { Label("Editar distribución…", systemImage: "rectangle.split.2x1") } }
            if space.nativeWindow == nil && (model.desktop?.displays.count ?? 0) > 1 {
                Menu("Asignar a pantalla") {
                    ForEach(model.desktop?.displays ?? [],id: \.id) { display in Button(display.builtin ? "MacBook" : display.name) { model.assignSpace(space.id,displayID:display.id) } }
                }
            }
            if space.nativeWindow == nil && !model.windows(in:space).isEmpty { Button { mergingSpace = space.id } label: { Label("Fusionar con…", systemImage: "rectangle.on.rectangle") } }
            if let family = model.state.dynamicMap?.families.first(where: { $0.sourceID == space.id || $0.childIDs.contains(space.id) }) {
                Button("Reunir grupo…") { model.prepareReunite(family.sourceID) }
            }
            Divider()
            Menu("Tamaño del espacio") {
                Button("Más ancho") { var rect = space.rect; rect.width += 1; model.setSpaceRect(space.id,rect) }.disabled(space.rect.width >= 64)
                Button("Más alto") { var rect = space.rect; rect.height += 1; model.setSpaceRect(space.id,rect) }.disabled(space.rect.height >= 64)
                Button("Menos ancho") { var rect = space.rect; rect.width = max(1,rect.width-1); model.setSpaceRect(space.id,rect) }.disabled(space.rect.width <= 1)
                Button("Menos alto") { var rect = space.rect; rect.height = max(1,rect.height-1); model.setSpaceRect(space.id,rect) }.disabled(space.rect.height <= 1)
            }
            if space.nativeWindow == nil && model.windows(in:space).isEmpty {
                Divider()
                Button(role: .destructive) { model.removeEmptySpace(space.id) } label: { Label("Eliminar espacio vacío", systemImage: "trash") }
            }
        }
    }
}

struct SpatialBoardView: View {
    @ObservedObject var model: AppModel
    let display: Display
    let unit: CGSize
    var editable = false
    var choosing = false
    var allowVacancies = true
    var selectedID: String?
    var originID: String?
    var open: ((Space, WindowIdentity?) -> Void)?
    var menu: ((Space) -> AnyView)?
    var vacancy: ((Int,Int) -> Void)?
    @State private var resize: (id:String,rect:SpaceRect)?
    @State private var spaceDrop: SpaceDropTarget?
    @State private var windowVacancy: GridPoint?
    @State private var hoveredVacancy: GridPoint?
    private var spaces: [Space] { model.boardSpaces(display) }
    private var outline:BoardOutline { BoardOutline(spaces:spaces) }
    private var minRow:Int { outline.minRow }
    private var minColumn:Int { outline.minColumn }
    private var rail:CGFloat { editable ? MapPresentation.creationRail : 0 }
    private var canvasSize:CGSize { MapPresentation.boardSize(spaces:spaces,editable:editable) }
    var body: some View {
        ZStack(alignment:.topLeading) {
            let neighbors = model.boardSelection(on: display)?.neighbors(on: display.id) ?? [:]
            if editable && allowVacancies {
                ForEach(outline.vacancies,id: \.self) { point in
                    Button { vacancy?(point.row,point.column) } label: {
                        let active = hoveredVacancy == point || windowVacancy == point
                        Image(systemName: active ? "plus.circle.fill" : "plus.circle")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(active ? Color.accentColor : Color.secondary.opacity(0.75))
                            .frame(width:vacancyFrame(point).width,height:vacancyFrame(point).height).contentShape(Rectangle())
                    }
                        .onHover { inside in
                            if inside { hoveredVacancy = point } else if hoveredVacancy == point { hoveredVacancy = nil }
                        }
                        .buttonStyle(.plain).accessibilityLabel("Crear espacio en fila \(point.row + 1), columna \(point.column + 1)").help("Clic para crear un espacio fijo. Arrastrá una app para crear uno temporal.")
                        .overlay {
                            WindowDropSurface(model:model,displayID:display.id,hover:{ placement in
                                windowVacancy = placement == nil ? nil : point
                            },drop:{ window,_ in
                                model.createSpaceAt(row:point.row,column:point.column,moving:window,displayID:display.id)
                            })
                        }
                        .background(windowVacancy == point ? Color.accentColor.opacity(0.25) : .clear,in:RoundedRectangle(cornerRadius:5))
                        .offset(x:vacancyFrame(point).minX,y:vacancyFrame(point).minY)
                }
            }
            ForEach(spaces) { space in
                card(space, neighbors: neighbors)
                    .frame(width:CGFloat(space.rect.width)*unit.width-10,height:CGFloat(space.rect.height)*unit.height-10)
                    .offset(x:rail+CGFloat(space.column-minColumn)*unit.width,y:rail+CGFloat(space.row-minRow)*unit.height)
                    .id(space.id)
            }
            if editable {
                SpaceMoveSurface(model:model,headers:spaces.map { space in
                    (space.id,CGRect(x:frame(space.rect).minX+8,y:frame(space.rect).minY+8,width:frame(space.rect).width-50,height:MapPresentation.headerHeight))
                },open:{ id in if let space = spaces.first(where: { $0.id == id }) { open?(space, nil) } },move:handleSpaceMove)
            }
            if let target = spaceDrop, let edge = target.edge, let sourceID = model.draggedSpace,
               let plan = try? SpaceInsertion.plan(spaces:insertionMembers(sourceID),sourceID:sourceID,targetID:target.id,edge:edge,
                                                   closesSourceGap:closesSourceGap(sourceID)) {
                ForEach(insertionMembers(sourceID).filter { plan[$0.id] != $0.rect || $0.id == sourceID }) { space in
                    if let rect = plan[space.id] {
                        ZStack {
                            if space.id == sourceID {
                                VStack(alignment:.leading,spacing:5) {
                                    Text(model.displayName(space)).font(.caption.weight(.medium))
                                    MiniLayoutView(snapshot:model.layout(space),windows:model.windows(in:space))
                                }.padding(8).background(.regularMaterial,in:MapPresentation.card)
                            }
                            MapPresentation.card.strokeBorder(Color.accentColor.opacity(0.7),style:StrokeStyle(lineWidth:2,dash:[5,4]))
                        }.frame(width:frame(rect).width,height:frame(rect).height)
                            .offset(x:frame(rect).minX,y:frame(rect).minY).allowsHitTesting(false)
                    }
                }
            }
            if let resize {
                let valid = fits(resize.rect,except:resize.id)
                MapPresentation.card.fill(valid ? Color.accentColor.opacity(0.16) : Color.red.opacity(0.16))
                    .overlay(MapPresentation.card.strokeBorder(valid ? Color.accentColor : .red,lineWidth:2))
                    .overlay(Text(valid ? "Soltá para aplicar" : "No cabe acá").font(.caption).padding(6).background(.regularMaterial,in:Capsule()))
                    .frame(width:CGFloat(resize.rect.width)*unit.width-10,height:CGFloat(resize.rect.height)*unit.height-10)
                    .offset(x:rail+CGFloat(resize.rect.column-minColumn)*unit.width,y:rail+CGFloat(resize.rect.row-minRow)*unit.height).allowsHitTesting(false)
            }
        }.frame(width:canvasSize.width,height:canvasSize.height,alignment:.topLeading)
            .onChange(of:model.organizingDrag) { if !model.organizingDrag { resize = nil; spaceDrop = nil; windowVacancy = nil } }
    }
    private func handleSpaceMove(_ point:CGPoint?, ended:Bool) {
        guard let point, let sourceID = model.draggedSpace else { spaceDrop = nil; return }
        if let target = spaces.first(where: { $0.id != sourceID && frame($0.rect).insetBy(dx:-5,dy:-5).contains(point) }) {
            let bounds = frame(target.rect)
            let local = CGPoint(x:point.x-bounds.minX,y:point.y-bounds.minY)
            let destination = SpaceDropTarget(id:target.id,point:local,size:bounds.size)
            spaceDrop = destination
            if ended {
                if let edge = destination.edge { model.insertSpace(sourceID,beside:target.id,edge:edge) }
                else { model.moveSpace(sourceID,to:target.id) }
                spaceDrop = nil
            }
        } else {
            spaceDrop = nil
            if ended, let vacancy = outline.vacancies.first(where: { vacancyFrame($0).contains(point) }),
               let source = model.projectedSpaces.first(where: { $0.id == sourceID }) {
                var rect = source.rect; rect.row = vacancy.row; rect.column = vacancy.column
                model.setSpaceRect(sourceID,rect,displayID:display.id)
            }
        }
    }
    private func frame(_ rect:SpaceRect) -> CGRect {
        CGRect(x:rail+CGFloat(rect.column-minColumn)*unit.width,y:rail+CGFloat(rect.row-minRow)*unit.height,
               width:CGFloat(rect.width)*unit.width-10,height:CGFloat(rect.height)*unit.height-10)
    }
    private func insertionMembers(_ sourceID:String) -> [Space] {
        guard !spaces.contains(where: { $0.id == sourceID }), let source = model.projectedSpaces.first(where: { $0.id == sourceID }) else { return spaces }
        return spaces + [source]
    }
    private func closesSourceGap(_ sourceID:String) -> Bool {
        model.desktop?.displays.count == 1 || spaces.contains(where: { $0.id == sourceID })
    }
    private func fits(_ rect: SpaceRect,except id: String) -> Bool {
        (1...64).contains(rect.width) && (1...64).contains(rect.height) && !spaces.contains { $0.id != id && $0.rect.overlaps(rect) }
    }
    private func vacancyFrame(_ point:GridPoint) -> CGRect {
        let gridWidth = canvasSize.width-rail*2, gridHeight = canvasSize.height-rail*2
        var x = rail+CGFloat(point.column-minColumn)*unit.width
        var y = rail+CGFloat(point.row-minRow)*unit.height
        var width = unit.width-10, height = unit.height-10
        if point.column < outline.minColumn { x = 0; width = rail-3 }
        if point.column >= outline.maxColumn { x = rail+gridWidth+3; width = rail-3 }
        if point.row < outline.minRow { y = 0; height = rail-3 }
        if point.row >= outline.maxRow { y = rail+gridHeight+3; height = rail-3 }
        return CGRect(x:x,y:y,width:width,height:height)
    }
    private func card(_ space: Space, neighbors: [Direction: String]) -> some View {
        let current = selectedID ?? model.currentSpace(on:display)?.id
        let chosen = (editable ? model.keyboardSelection?.selected[display.id]?.spaceID : nil) ?? current
        let symbols: [Direction: String] = [.left: "←", .right: "→", .up: "↑", .down: "↓"]
        let badge = Direction.allCases.compactMap { neighbors[$0] == space.id ? symbols[$0] : nil }.joined(separator: " ")
        return SpaceMiniCard(model:model,space:space,editable:editable,choosing:choosing,chosen:chosen == space.id,origin:(originID ?? current) == space.id && chosen != space.id,badge:badge,
            open:{ open?(space, $0) },menu:menu?(space),resize:{ rect,ended in
                if ended {
                    if rect != space.rect && fits(rect,except:space.id) { model.setSpaceRect(space.id,rect) }
                    resize = nil; model.organizingDrag = false
                } else {
                    resize = (space.id,rect); model.organizingDrag = true
                }
            },unit:unit,dropTarget:spaceDrop?.id == space.id ? spaceDrop : nil)
    }
}

private struct SpaceMiniCard: View {
    @ObservedObject var model: AppModel
    let space: Space
    let editable: Bool
    let choosing: Bool
    let chosen: Bool
    let origin: Bool
    let badge: String
    let open: (WindowIdentity?) -> Void
    let menu: AnyView?
    let resize: (SpaceRect,Bool) -> Void
    let unit: CGSize
    let dropTarget: SpaceDropTarget?
    @State private var windowTargeted = false
    @State private var hovered = false
    private var empty: Bool { space.nativeWindow == nil && model.windows(in: space).isEmpty }
    private var canDelete: Bool { editable && empty && !choosing && !model.organizingDrag && model.desktop?.windows != nil }
    private var focused: Bool { editable && model.keyboardSpaceID == space.id }
    private var highlight: Bool { chosen || focused || windowTargeted && model.draggedWindow != nil }
    private var stroke: Color {
        if highlight { return .accentColor }
        if hovered && editable { return .accentColor.opacity(0.65) }
        return .secondary.opacity(origin ? 0.7 : 0.25)
    }

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 4) {
                if let menu { header.contextMenu { menu } } else { header }
                if editable, let menu {
                    Menu { menu } label: {
                        Image(systemName:"ellipsis").frame(width:26,height:24).contentShape(Rectangle())
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("Acciones del espacio").accessibilityLabel("Acciones de \(model.displayName(space))")
                }
            }.frame(height: MapPresentation.headerHeight)
            if empty {
                emptyTile
            } else {
                MiniLayoutView(snapshot:model.layout(space),windows:model.windows(in:space),model:editable ? model : nil,spaceID:space.id,onOpen:{ window in
                    open(window.identity)
                })
                .clipShape(MapPresentation.tile)
                .contentShape(MapPresentation.tile).onTapGesture { open(nil) }
            }
        }
        .padding(8)
        .background(Color(nsColor: .controlBackgroundColor).opacity(empty ? 0.3 : 0.62), in: MapPresentation.card)
        .background(highlight ? Color.accentColor.opacity(0.28) : .clear, in: MapPresentation.card)
        .overlay(MapPresentation.card.strokeBorder(stroke, lineWidth: highlight ? 2 : 1).allowsHitTesting(false))
        .onHover { hovered = $0 }
        .overlay {
            if editable && model.draggedSpace == nil && model.draggedWindow == nil {
                ResizeBorder(rect:space.rect,unit:unit,onResize:resize)
            }
        }
        .overlay { SpaceDropHighlight(target:dropTarget).allowsHitTesting(false) }
        .opacity(model.draggedSpace == space.id ? 0.55 : 1)
        .overlay {
            if editable, space.nativeWindow == nil {
                WindowDropSurface(model:model,spaceID:space.id,hover:{ placement in windowTargeted = placement != nil },drop:{ window,_ in model.moveWindow(window,to:space.id) })
            }
        }
    }

    private var emptyTile: some View {
        ZStack {
            MapPresentation.tile.strokeBorder(.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .contentShape(MapPresentation.tile).onTapGesture { open(nil) }
            VStack(spacing: 8) {
                if editable {
                    Label(choosing ? "Elegir este espacio" : model.draggedWindow == nil ? "Arrastrá una app acá" : "Soltá para mover", systemImage: "rectangle.dashed")
                        .font(.callout).foregroundStyle(.secondary).allowsHitTesting(false)
                } else {
                    Image(systemName: "rectangle.dashed").font(.title2).foregroundStyle(.secondary)
                }
                if canDelete {
                    Button(role: .destructive) { model.removeEmptySpace(space.id) } label: {
                        Label("Eliminar", systemImage: "trash").padding(.horizontal, 4)
                    }
                    .controlSize(.small).buttonStyle(.bordered)
                    .help("Eliminar espacio vacío · ⌘Z para deshacer")
                    .accessibilityLabel("Eliminar espacio vacío")
                }
            }
        }
    }
    private var header: some View {
        HStack(spacing:4) {
            if editable {
                VStack(spacing:2) {
                    ForEach(0..<3) { _ in HStack(spacing:2) { Circle().frame(width:3,height:3); Circle().frame(width:3,height:3) } }
                }.foregroundStyle(.secondary).frame(width:14).accessibilityHidden(true)
            }
            if chosen { Image(systemName: focused ? "keyboard.fill" : "checkmark.circle.fill").foregroundStyle(.tint) }
            if space.nativeWindow != nil { Image(systemName:"arrow.up.left.and.arrow.down.right").font(.caption2) }
            if origin { Image(systemName:"circle.inset.filled").font(.system(size:9)).help("Espacio actual") }
            Text(model.displayName(space)).font(.system(size:13,weight:.semibold)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength:0)
            if space.createdForWindow == true {
                Image(systemName: "clock").font(.caption).foregroundStyle(.secondary)
                    .help("Se retira al mover la última ventana. Para conservarlo, usá el menú del espacio.")
            }
            if !badge.isEmpty {
                Text(badge).font(.system(size: 12, weight: .bold)).foregroundStyle(.tint)
                    .padding(.horizontal, 5).frame(height: 19).background(Color.accentColor.opacity(0.12), in: Capsule()).fixedSize()
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.leading).contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open(nil) }
            .accessibilityLabel("Espacio completo: \(model.displayName(space))")
            .accessibilityValue(chosen ? "Seleccionado" : origin ? "Actual" : "")
            .help(editable ? "Arrastrá este encabezado: bordes para insertar, centro para intercambiar" : model.displayName(space))
    }
}

struct SpatialHUDView: View {
    @State private var previews = PreviewSession()
    @ObservedObject var model:AppModel
    let display:Display
    private var selectedID:String? { model.gestureSelection?.selected[display.id]?.spaceID }
    var body:some View {
        VStack(spacing:8) {
            HStack {
                Text(display.builtin ? "MacBook" : display.name).font(.caption.weight(.medium))
                Spacer()
                if let selection = model.gestureSelection {
                    Text(selection.isAtOrigin
                         ? (selection.atBoundary ? "Borde del mapa" : "Soltá para cancelar")
                         : (selection.atBoundary ? "Límite · soltá para abrir" : "Soltá para abrir"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ScrollViewReader { proxy in
                ScrollView([.horizontal,.vertical]) {
                    SpatialBoardView(model:model,display:display,unit:MapPresentation.unit,selectedID:selectedID,originID:model.gestureSelection?.origin[display.id]?.spaceID)
                }.scrollIndicators(.hidden)
                    .onAppear { if let selectedID { proxy.scrollTo(selectedID,anchor:.center) } }
                    .onChange(of:selectedID) { if let selectedID { proxy.scrollTo(selectedID,anchor:.center) } }
            }
        }.padding(10).background(MapGlass())
            .windowPreviews(previews, model: model, request: PreviewRequest(model: model, displays: [display]))
    }
}

enum ResizeCursor {
    private static let descending = make(descending:true)
    private static let ascending = make(descending:false)
    static func diagonal(descending:Bool) -> NSCursor { descending ? self.descending : ascending }
    private static func make(descending:Bool) -> NSCursor {
        let image = NSImage(size:NSSize(width:24,height:24),flipped:false) { _ in
            let start = NSPoint(x:5,y:descending ? 19 : 5)
            let end = NSPoint(x:19,y:descending ? 5 : 19)
            let sign:CGFloat = descending ? -1 : 1
            let path = NSBezierPath()
            path.move(to:start); path.line(to:end)
            path.move(to:NSPoint(x:start.x+6,y:start.y));path.line(to:start);path.line(to:NSPoint(x:start.x,y:start.y+6*sign))
            path.move(to:NSPoint(x:end.x-6,y:end.y));path.line(to:end);path.line(to:NSPoint(x:end.x,y:end.y-6*sign))
            path.lineCapStyle = .round;path.lineJoinStyle = .round
            NSColor.white.setStroke();path.lineWidth = 4;path.stroke()
            NSColor.black.setStroke();path.lineWidth = 2;path.stroke()
            return true
        }
        return NSCursor(image:image,hotSpot:NSPoint(x:12,y:12))
    }
}
