import AppKit
import GridCore
import SwiftUI

/// The set of connected screens owns these controls. Moving the last window
/// away from one board must never remove its switch or shrink the hit area.
struct DisplaySwitcher: View {
    @ObservedObject var model: AppModel
    @Binding var selection: String

    var body: some View {
        let displays = model.desktop?.displays ?? []
        let counts = displays.map { model.boardSpaces($0).count }
        if displays.count > 1 {
            ScrollViewReader { proxy in
                GeometryReader { viewport in
                    ScrollView(.horizontal) {
                        HStack(spacing: 3) {
                            ForEach(Array(displays.enumerated()), id: \.element.id) { index, display in
                                let title = display.builtin ? "MacBook" : display.name
                                let duplicate = displays.filter { !$0.builtin && $0.name == title }.count > 1
                                tab(id: display.id, title: duplicate ? "\(title) · \(display.monitor)" : title,
                                    icon: display.builtin ? "laptopcomputer" : "display",
                                    count: counts[index], shortcut: index + 1)
                            }
                            tab(id: "all", title: "Todas", icon: "rectangle.on.rectangle",
                                count: counts.reduce(0,+), shortcut: 0)
                        }
                        .padding(3)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .frame(minWidth: viewport.size.width)
                    }
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .onChange(of: selection, initial: true) { proxy.scrollTo(selection, anchor: .center) }
                }
            }
            .frame(height: MapPresentation.switcherHeight)
        }
    }

    private func tab(id: String, title: String, icon: String, count: Int, shortcut: Int) -> some View {
        let selected = selection == id
        let label = id == "all" ? "Todas las pantallas" : title
        let button = Button { selection = id } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                Text(title).lineLimit(1).truncationMode(.middle)
                Text("\(count)").font(.caption.monospacedDigit()).padding(.horizontal, 5).frame(minWidth: 18, minHeight: 16)
                    .background(.primary.opacity(0.1), in: Capsule())
            }
            .font(.callout.weight(.medium))
            .foregroundStyle(selected ? Color.white : .primary)
            .padding(.horizontal, 9).frame(width: id == "all" ? 110 : 162, height: 28)
            .background(selected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(count == 1 ? "1 espacio" : "\(count) espacios")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(id == "all" ? "Ver todas las pantallas para mover ventanas entre ellas" : "Ver los espacios de \(label)")
        .id(id)
        return Group {
            if shortcut <= 9 { button.keyboardShortcut(KeyEquivalent(Character(String(shortcut))), modifiers: .command) }
            else { button }
        }
    }
}

extension View {
    func toolbarTip(_ text: String, alignment: Alignment = .topTrailing) -> some View {
        modifier(ToolbarTip(text: text, alignment: alignment))
    }
}

/// Native tooltips can stay hidden while another app owns the menu bar.
/// Keep the hint in the nonactivating panel and leave all clicks to the control.
private struct ToolbarTip: ViewModifier {
    let text: String
    let alignment: Alignment
    @State private var hovered = false
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .frame(width: 28, height: 28)
            .accessibilityHint(text)
            .background(ToolbarTracking { inside in
                hovered = inside
                if !inside { visible = false }
            })
            .task(id: hovered) {
                guard hovered else { return }
                do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
                visible = true
            }
            .overlay(alignment: alignment) {
                if visible {
                    Text(text).font(.callout.weight(.medium)).foregroundStyle(.white)
                        .fixedSize().padding(.horizontal, 9).padding(.vertical, 5)
                        .background(.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 7))
                        .shadow(color: .black.opacity(0.18), radius: 3, y: 2)
                        .offset(y: 32)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .zIndex(hovered ? 1 : 0)
    }
}

private struct ToolbarTracking: NSViewRepresentable {
    let changed: (Bool) -> Void
    func makeNSView(context: Context) -> TrackingView { TrackingView() }
    func updateNSView(_ view: TrackingView, context: Context) { view.changed = changed }

    final class TrackingView: NSView {
        var changed: ((Bool) -> Void)?
        override init(frame: NSRect) {
            super.init(frame: frame)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func mouseEntered(with event: NSEvent) { changed?(true) }
        override func mouseExited(with event: NSEvent) { changed?(false) }
    }
}
