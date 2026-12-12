import SwiftUI

struct SettingsGuide: View {
    var body: some View {
        SettingsSection(title: "Atajos del mapa") {
            shortcut("Buscar apps, ventanas y espacios", "⌘ F")
            SettingsDivider()
            shortcut("Ver una pantalla o todas", "⌘ 1–9", "⌘ 0")
            SettingsDivider()
            shortcut("Seleccionar y abrir un espacio", "← ↑ ↓ →", "↩")
            SettingsDivider()
            shortcut("Eliminar un espacio vacío", "⌫")
            SettingsDivider()
            shortcut("Deshacer el último cambio", "⌘ Z")
            SettingsDivider()
            shortcut("Volver al mapa o cerrarlo", "Esc")
        }
        SettingsSection(title: "Organizar ventanas") {
            topic("hand.draw", "Recorrer sin abrir cada espacio", "Con los gestos iniciales, deslizá tres dedos para mover una pantalla o cuatro para mover todas. Mantené el contacto para seguir recorriendo. Soltá para abrir o volvé al origen para cancelar.")
            SettingsDivider()
            topic("pin", "Dejar una ventana flotante", "Con clic derecho sobre una ventana, elegí Flotante para moverla libremente. Flotante por encima muestra una vista en vivo si otra app la tapa. Requiere Grabación de pantalla. Dejá el puntero encima un instante para activar la ventana.")
            SettingsDivider()
            topic("plus", "Crear un espacio", "Arrastrá una ventana al + para crear un espacio temporal. Se retira al mover la última ventana. Para conservarlo, usá el menú de la tarjeta o crealo con un clic en +.")
            SettingsDivider()
            topic("rectangle.split.2x1", "Dividir o apilar", "Arrastrá una ventana al borde de otra para dividir el espacio o al centro para apilarlas.")
            SettingsDivider()
            topic("arrow.up.and.down.and.arrow.left.and.right", "Mover o renombrar un espacio", "Arrastrá el encabezado a un borde para insertar el espacio o al centro para intercambiar posiciones. Para darle un nombre, elegí Renombrar en su menú.")
            SettingsDivider()
            topic("display.2", "Desconectar una pantalla", "Los grupos se separan en espacios vecinos y las pilas se conservan. Al reconectar, se reúnen los grupos que no hayas modificado.")
        }
    }

    private func shortcut(_ title: String, _ keys: String...) -> some View {
        HStack {
            Text(title)
            Spacer()
            ForEach(keys, id: \.self) { key in
                Text(key).font(.system(.callout, design: .rounded).weight(.medium)).fixedSize()
                    .padding(.horizontal, 8).frame(minWidth: 32, minHeight: 23)
                    .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
            }
        }.padding(.horizontal, 16).padding(.vertical, 8)
    }

    private func topic(_ symbol: String, _ title: String, _ detail: String) -> some View {
        DisclosureGroup {
            Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
        } label: {
            Label(title, systemImage: symbol).fontWeight(.medium).foregroundStyle(.primary)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }
}
