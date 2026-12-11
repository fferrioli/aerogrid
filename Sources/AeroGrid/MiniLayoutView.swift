import AppKit
import SwiftUI
import GridCore

struct MiniLayoutView: View {
    let snapshot: LayoutSnapshot
    let windows: [WindowInfo]
    var model: AppModel? = nil
    var spaceID: String? = nil
    var onOpen: ((WindowInfo) -> Void)? = nil
    @State private var preview: LayoutSnapshot?
    @State private var previewLabel = ""
    private var owners: Set<WindowIdentity> { Set(windows.map(\.identity)) }
    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                if let tree = snapshot.tree.retaining(owners, boot: snapshot.boot) {
                    node(tree, size: geometry.size, depth: 0)
                } else {
                    Text(windows.isEmpty ? "Arrastrá una app acá" : "")
                        .font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                ForEach(snapshot.floating, id: \.id) { frame in
                    if let window = windows.first(where: { $0.id == frame.id && $0.pid == frame.pid && $0.boot == snapshot.boot }) {
                        let rect = Self.floatingRect(frame, in: geometry.size, single: windows.count == 1)
                        windowTile(window, size: rect.size)
                            .background(.regularMaterial, in: MapPresentation.tile)
                            .overlay(MapPresentation.tile.strokeBorder(window.mode == .pinned ? Color.accentColor : .secondary.opacity(0.6)))
                            .shadow(color: .black.opacity(0.24), radius: 3, y: 1)
                            .offset(x: rect.minX, y: rect.minY)
                    }
                }
                if let preview {
                    MiniLayoutView(snapshot: preview, windows: windows + incomingWindows)
                        .background(.regularMaterial).overlay(alignment: .bottom) {
                            Text(previewLabel).font(.caption2.weight(.medium)).padding(4).background(.regularMaterial, in: Capsule())
                        }.allowsHitTesting(false)
                }
            }.clipped()
        }
    }
    static func floatingRect(_ item: FloatingLayout, in size: CGSize, single: Bool) -> CGRect {
        if single { return CGRect(origin: .zero, size: size) }
        let width = min(size.width, max(48, size.width * item.width))
        let height = min(size.height, max(38, size.height * item.height))
        return CGRect(x: min(size.width - width, max(0, size.width * item.x)),
                      y: min(size.height - height, max(0, size.height * item.y)), width: width, height: height)
    }
    private var incomingWindows: [WindowInfo] {
        guard let incoming = model?.draggedWindow else { return [] }
        return (model?.desktop?.windows ?? []).filter { $0.identity == incoming && !owners.contains(incoming) }
    }
    private func node(_ value: LayoutNode, size: CGSize, depth: Int) -> AnyView {
        if let id = value.id, let window = windows.first(where: { $0.id == id && $0.pid == value.pid && $0.boot == snapshot.boot }) {
            return AnyView(dropTarget(windowTile(window,size:size), group:Set([id])))
        }
        let children = value.children ?? []
        if value.layout == "accordion" || depth >= 12 {
            let members = windows.filter { value.ids.contains($0.id) }
            return AnyView(dropTarget(VStack(spacing: 3) {
                HStack(spacing: 3) { Image(systemName:"rectangle.on.rectangle"); Text("\(members.count)") }.font(.caption2).foregroundStyle(.secondary)
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(members) { window in windowTile(window,size:CGSize(width:max(30,min(55,size.width / 2)),height:max(24,size.height - 27))) }
                    }
                }.scrollIndicators(.hidden)
            }.padding(3).frame(width:max(0,size.width),height:max(0,size.height)).background(.quaternary,in:MapPresentation.tile), group:Set(value.ids)))
        }
        guard !children.isEmpty else { return AnyView(Color.clear) }
        let vertical = value.orientation == "v"
        let total = children.reduce(0) { $0 + max(0.001,$1.weight) }
        let length = max(0,(vertical ? size.height : size.width) - CGFloat(children.count - 1) * 3)
        let panes = ForEach(Array(children.enumerated()),id: \.offset) { _, child in
            let extent = length * CGFloat(max(0.001,child.weight) / total)
            node(child,size:CGSize(width:vertical ? size.width : extent,height:vertical ? extent : size.height),depth:depth+1)
        }
        if vertical { return AnyView(VStack(spacing:3) { panes }) }
        return AnyView(HStack(spacing:3) { panes })
    }
    @ViewBuilder private func windowTile(_ window: WindowInfo, size: CGSize) -> some View {
        let image = ApplicationIcon.image(window)
        let single = spaceID != nil && windows.count == 1 && model?.spaces.first(where: { $0.id == spaceID })?.automaticName != false
        let showsName = !single && size.width > 62 && size.height > 53
        let side = max(0, min(single ? 58 : 40, size.width - 6, size.height - (showsName ? 20 : 6)))
        let tile = WindowThumbnail(window: window, size: size) {
            VStack(spacing:3) {
                Image(nsImage:image).resizable().scaledToFit().frame(width:side,height:side)
                if showsName { Text(window.appName).font(.caption).lineLimit(1) }
            }
        }.frame(width:max(0,size.width),height:max(0,size.height))
            .background(LinearGradient(colors: [Color.primary.opacity(0.075), Color.primary.opacity(0.035)], startPoint: .top, endPoint: .bottom), in: MapPresentation.tile)
            .clipShape(MapPresentation.tile)
            .overlay(alignment: .topTrailing) {
                if window.floating {
                    Image(systemName: window.raiseFailed == true ? "exclamationmark.triangle.fill" : window.mode.symbol)
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 18, height: 18)
                        .background(window.raiseFailed == true ? Color.orange : window.mode == .pinned ? Color.accentColor : Color.black.opacity(0.7), in: Circle())
                        .padding(3).allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle()).help("\(window.appName) · \(window.title)")
            .onTapGesture { onOpen?(window) }
            .accessibilityLabel("\(window.appName), \(window.title), \(window.mode.title)")
        if let model {
            tile.overlay {
                WindowDragSource(model:model,window:window,spaceID:spaceID,open:{ onOpen?(window) })
            }.opacity(model.draggedWindow == window.identity ? 0.45 : 1)
        } else { tile }
    }
    private func dropTarget<V:View>(_ view: V, group: Set<UInt32>) -> some View {
        view.overlay {
            if let model, let spaceID, model.spaces.first(where: { $0.id == spaceID })?.nativeWindow == nil {
                WindowDropSurface(model:model,priority:2,spaceID:spaceID,group:group,acceptsFloating:false,hover:{ placement in
                    guard let placement, let incoming = model.draggedWindow,
                          let result = model.placementPreview(incoming,in:spaceID,group:group,placement:placement) else {
                        preview = nil; return
                    }
                    preview = result; previewLabel = placement.label
                },drop:{ window,placement in model.placeWindow(window,in:spaceID,group:group,placement:placement) })
            }
        }
    }
}

enum ApplicationIcon {
    static let cache = NSCache<NSString,NSImage>()
    static func image(_ window:WindowInfo) -> NSImage {
        let key = "\(window.bundleID):\(window.pid)" as NSString
        if let image = cache.object(forKey:key) { return image }
        let running = NSRunningApplication(processIdentifier:window.pid)?.icon
        let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier:window.bundleID).map { NSWorkspace.shared.icon(forFile:$0.path) }
        let image = running ?? installed ?? NSImage(systemSymbolName:"macwindow",accessibilityDescription:window.appName)!
        cache.setObject(image,forKey:key)
        return image
    }
}
