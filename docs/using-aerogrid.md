# Using AeroGrid

[Install](../README.md#build-and-install) · [See the demo](../demo/) · [Troubleshoot](troubleshooting.md)

## Open the map

Click the menu bar icon to keep **Tus espacios** open until you choose a space, click outside or press Escape. If top-edge opening is enabled, hover at the top center of the screen for a temporary view. Change the delay under **Ajustes → Espacios**.

Use the arrow keys to preview a neighboring card and Return to open it. **⌘1** through **⌘9** select screens in tab order. **⌘0** shows all boards. **⌘F** searches by application, window title or space name across every display.

Right-click the menu bar icon for settings, updates, recovery or pause. Pausing stops gesture input and window management. Start at login is optional under **Ajustes → General**.

## Organize a workspace

- Click **+** to reserve an empty space. Drop a window on **+** to make a temporary space. Moving the last window out of a temporary space retires its card once the move is confirmed. Closing an app alone leaves the card in place.
- Choose **Conservar cuando quede vacío** to keep a temporary space. **Renombrar…** gives a normal card a permanent name. **Usar nombre automático** restores the title based on its apps.
- Drag a card by its header to move all of its windows together. Drop on an edge to insert the space or in the center to swap positions. Drag an app inside the organizer to move just one window. Use **⌘Z** to undo an organization change.

## Float a window

Right-click a window in the map or search results, or use the active app section of the menu bar icon's context menu. For overlapping windows use **Modo de ventana** on the card.

| Mode | What happens |
| --- | --- |
| **En mosaico** | Joins the tiled layout. AeroGrid tries to restore the previous slot when the other panes are unchanged. |
| **Flotante** | Leaves the split so you can move and resize the window freely. Works without screen capture. |
| **Flotante por encima** | Keeps a silent live view visible when another app covers the window. Requires Screen Recording independently of map previews. |

For a pinned calculator, rest the pointer over the live view to bring the original forward and give it keyboard focus. A quick click can operate a verified native button, checkbox or radio button directly. Other content may need a second click after activation. To unpin, right-click the live view before activation or use the window menu.

The live view stays on its own workspace, hides during navigation and does not override windows of the same app. Protected content may be unavailable.

## Control what previews show

Enable previews from the eye menu or **Ajustes → Espacios → Mostrar el contenido de las ventanas**. Allow **AeroGrid** in **System Settings → Privacy & Security → Screen & System Audio Recording**. Reopen if macOS asks, then choose **Volver a comprobar**.

The map and gesture panel show still images for up to 48 windows. Search can preview a selected window individually. Protected, unavailable or offscreen windows may show an icon or blank image. No audio is captured.

- Use **Actualizar vistas previas** to refresh snapshots or **Mostrar solo íconos** to turn them off.
- Small thumbnails can stay in memory for up to 15 seconds after capture. Turn off **Reutilizar miniaturas durante 15 segundos** to discard them when the panel closes. Enlarged search images are never cached.

## Customize gestures

In **Ajustes → Gestos**, select a finger count and modifier combination, then choose an action and scope for each direction. **Nuevo gesto** suggests an unused combination. **Saltar espacios vacíos** skips empty cards while swiping and keeps them accessible in the map.

**Probar gestos** tests the draft without moving windows. Leaving the page ends the test. Press **⌘S** to save or choose **Revertir** to discard edits. **Restablecer gestos** resets only the gesture controls in the draft. AeroGrid leaves system gesture preferences unchanged.

## Work across displays

A fullscreen window appears on its physical display. macOS may need you to visit a new fullscreen Space once before AeroGrid can see it. Drag its card to an empty spot or **+** on the same monitor. Long gaps collapse to a single **+** without changing saved positions.

Unplug an ultrawide with an editor beside two stacked terminals. On the MacBook the editor gets one space and the two terminals stay stacked in a neighboring space. Reconnecting restores groups that stayed unchanged. Edits made while disconnected are preserved. Choose **Reunir grupo** to reunite a group manually.

## Save a layout

Open **Setups → Guardar setup actual…** to name a layout. Applying it moves matching open apps, leaves other windows alone and offers to open missing apps. One Undo reverses the organization change.

**Restaurar lugares** uses the most recently remembered positions. AeroGrid also tries to match reopened apps during the first few minutes after login. Windows placed by your own workspace rules keep their assignments.
