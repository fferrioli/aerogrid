import SwiftUI

private struct SettingsSurface: ViewModifier {
    var highlighted = false
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let fill = scheme == .dark ? Color.white.opacity(0.045) : Color(nsColor: .controlBackgroundColor)
        content
            .background(highlighted ? Color.accentColor.opacity(0.09) : fill, in: shape)
            .overlay(shape.strokeBorder(highlighted ? Color.accentColor.opacity(0.6) : .primary.opacity(0.10))
                .allowsHitTesting(false))
    }
}

struct SettingsCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(SettingsSurface())
    }
}

struct SettingsSection<Content: View>: View {
    let title: String
    var immediate = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if immediate {
                    Label("Se aplica al instante", systemImage: "bolt")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.horizontal, 2)
            SettingsCard(content: content)
        }
    }
}

struct SettingsRow<Control: View>: View {
    let symbol: String
    let title: String
    var detail: String? = nil
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary).frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                if let detail {
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            control().fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }
}

struct SettingsSwitch: View {
    let symbol: String
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        SettingsRow(symbol: symbol, title: title, detail: detail) {
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        .accessibilityElement(children: .combine)
    }
}

struct SettingsDivider: View {
    var body: some View { Divider().padding(.leading, 48).padding(.trailing, 16) }
}

struct SettingsShortcut: View {
    let symbol: String
    let title: String
    let detail: String
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.title2.weight(.medium)).foregroundStyle(.tint)
                    .frame(width: 36, height: 36)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).fontWeight(.semibold)
                    Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
            }
            .padding(14).frame(maxWidth: .infinity, minHeight: 76)
            .modifier(SettingsSurface(highlighted: hovered && enabled))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 }
    }
}
