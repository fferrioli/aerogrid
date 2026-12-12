<div align="center">

# AeroGrid

**A spatial home for your Mac’s windows.**

Arrange apps visually. Move between spaces with your trackpad. Keep your setup when you unplug.

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-171717?logo=apple&logoColor=white)](#requirements)
[![Swift 6.2+](https://img.shields.io/badge/Swift-6.2%2B-F05138?logo=swift&logoColor=white)](#build-and-install)
[![Status: experimental](https://img.shields.io/badge/status-experimental-D8A657)](#project-status)

[🎬 Watch the demo](docs/media/AeroGrid-Demo-Opus.mp4) · [🚀 Get started](#build-and-install) · [📖 Guía en español](BUILD-ON-ANOTHER-MAC.md)

</div>

[![Watch AeroGrid in action — gesture navigation, visual organization, and multiple displays](docs/media/AeroGrid-Demo-Opus.jpg)](docs/media/AeroGrid-Demo-Opus.mp4)

> 🎬 **80-second animated demo**, created with Claude Opus. Shows everyday navigation, held-gesture previews, drag-and-drop organization, and coordinated displays. This is an animated recreation with fictional content, not a screen recording. [Download MP4](https://raw.githubusercontent.com/fferrioli/aerogrid/main/docs/media/AeroGrid-Demo-Opus.mp4) · [Animation source and storyboard](demo/)

## 🗺️ Your apps have a place

Keep conversations on the left, browsers in the middle, and editors on the right. AeroGrid gives your work a spatial map: each space can contain one app, a split layout, or a stack of windows. Positions stay meaningful as you add, move, or resize spaces.

AeroGrid is a native macOS menu bar app built around a bundled, modified [AeroSpace](https://github.com/nikitabobko/AeroSpace) window engine. You organize through AeroGrid’s interface; no keyboard shortcuts or separate AeroSpace installation are required.

## ✨ What you can do

| | |
|---|---|
| 🧭 **Navigate in every direction** | Swipe left, right, up, or down. Hold contact to explore the map, then lift to open your selection. |
| 🪄 **Organize visually** | Open a floating overview with a menu bar click or a brief hover at the top center of the screen. Drag app cards between spaces. |
| 🧩 **See the arrangement** | See app icons or optional window snapshots in the actual split or stacked layout. Enlarge the selected window in search. |
| 📦 **Move whole setups** | Drag a space by its header to move or reorder it while keeping its apps and arrangement together. Undo organization changes. |
| 🖥️ **Work across displays** | Navigate only the display under your pointer or move all displays together. Each connected display has its own board. |
| 🔌 **Unplug without losing your place** | Parallel app groups become neighboring spaces on the laptop. Existing stacks stay together. Reconnect to restore unchanged groups. |
| 🔲 **Organize fullscreen apps** | An app entering native fullscreen gets a neighboring destination when it was sharing a space. Drag its card to an empty space or **+** on the same display without moving other apps. |
| 🔁 **Your setup comes back after a restart** | Each space remembers which apps go there and how they were arranged. For a few minutes after you log in, reopened apps return to their spaces automatically; later, **Restaurar lugares** in the organizer or the menu does it on demand, as one undoable step. Apps placed by your own `on-window-detected` rules are left alone. |
| 🗂️ **Named setups** | Save the current organization with a name from the organizer, then apply it from the organizer or the menu bar. Applying moves open apps to their saved spaces in one undoable step, leaves everything else where it is, and offers to open missing apps. |
| 🔄 **Update from the menu** | Get an update indicator, prepare the update in the background, and install with one click. |

## 🧑‍💻 A typical workflow

1. Put an editor beside a terminal in one space, research in another, and chat nearby.
2. Swipe with three fingers to move between them. Keep your fingers down and continue moving to preview more destinations; lift to choose.
3. Hover near the camera area to open **Tus espacios**. Drag an app to a different space, an empty destination, or a **+**.
4. Drop on a window’s edge to split the layout, or in its center to stack. Drag a space’s header to move the entire setup.

The map grows from the spaces you use. Intentional gaps preserve your columns; navigation skips those gaps while keeping explicitly created empty spaces reachable.

## 🖐️ Gestures

Open **Ajustes → Gestos** to choose a finger count and modifier combination. Each row shows the physical swipe and its action, including reversed directions. Click a row to change its action or scope, edit the combination, or remove it. **Nuevo gesto** suggests an unused combination.

**Probar gestos** tries your draft without moving AeroGrid spaces or windows. The header shows the recognized motion and target. Leave the page or click **Finalizar prueba** to resume the saved gestures. Use **Guardar** (⌘S) to apply a draft or **Revertir** to discard it. **Restablecer gestos** resets just the gesture controls in the draft.

The default bindings are listed below. Choose the active display under **Ajustes → Espacios**. **Guía rápida** lists map shortcuts and window controls.

| Gesture | Result |
|---|---|
| **3-finger swipe** in any direction | Navigate the display under the pointer |
| **4-finger swipe** in any direction | Navigate all connected displays together |
| **Continue moving without lifting** | Explore further destinations in the preview |
| **Lift your fingers** | Open the final selection |
| **Return to the starting space, then lift** | Cancel the selection |

A quick flick moves one neighbor. After holding contact briefly, further movement explores the map; resting your fingers does not repeat navigation.

Remap conflicting gestures in **System Settings → Trackpad → More Gestures** and, if enabled, three-finger dragging in Accessibility. AeroGrid does not change macOS gesture preferences for you.

<a id="build-and-install"></a>

## 🚀 Build and install

The current installation path is to build from source. Both the app and its matching window engine are included in this repository.

<a id="requirements"></a>

### 🧰 Requirements

- **macOS 14 or later** to run AeroGrid.
- **Swift 6.2 or later** and a compatible macOS SDK from Xcode or Command Line Tools. The build toolchain has its own macOS requirements.
- **Python 3.9 or later** for installation.
- A compatible multitouch trackpad for gesture navigation, and internet access for the initial Swift dependency download.

### 1. 🔨 Build

```sh
git clone https://github.com/fferrioli/aerogrid.git
cd aerogrid
zsh scripts/build.sh
```

### 2. 📦 Install

Quit other window managers first. If updating AeroGrid, choose **Salir de AeroGrid** from its menu before replacing the installed apps.

```sh
python3 scripts/install.py
open "$HOME/Applications/AeroGrid.app"
```

Installation is per user and requires no `sudo`. The installer backs up existing AeroSpace configuration, preserves unrelated rules, and creates a minimal configuration on a clean Mac. The original AeroSpace app is kept available.

### 3. 🔐 Allow Accessibility

In **System Settings → Privacy & Security → Accessibility**, enable both:

- **AeroGrid** — gestures and the interface.
- **AeroGrid Backend** — window management.

If an entry is missing, add its app from `~/Applications` with **+**. Then click **Recuperar** in AeroGrid.

AeroGrid uses one menu bar icon. Click it to organize; right-click for settings, recovery, pause/resume, and quit. Pause stops both gesture input and window management. Start at login is optional in settings.

Local builds use ad-hoc signing and do not require a paid Apple Developer membership. Ad-hoc signatures change with every build, so each reinstall or update asks for Accessibility again. To keep the approval across builds, run `python3 scripts/setup-signing.py` once: it creates a self-signed **AeroGrid Local Code Signing** identity in your login keychain, and the installer then signs both apps with it. Approve Accessibility once more after the first signed install; later installs keep it. It does not mark the certificate as trusted or change Gatekeeper; `python3 scripts/setup-signing.py --remove` deletes it. There is currently no notarized release; managed Macs may restrict locally built apps too. See the [Spanish installation guide](BUILD-ON-ANOTHER-MAC.md) for a step-by-step walkthrough.

### Using the interface

Click the menu bar icon to keep **Tus espacios** open until you choose a space, click outside or press Escape. A hover preview closes when the pointer leaves. Right-click or Control-click the icon for **Ajustes…**, pause, recovery, Undo, and updates. Right-click an app tile to move a window or a header to organize a whole space.

With multiple displays, click a screen name in **Tus espacios** or press ⌘1 through ⌘9 in displayed order. The number next to each screen counts its spaces. Choose **Todas** (⌘0) to drag windows between displays. Hover over a toolbar icon to see what it does.

In **Tus espacios**, a fullscreen window appears on its physical display even if the rest of its workspace is elsewhere. Long gaps collapse to a **+** without moving saved spaces. The arrow keys preview the next card and Return opens it. Click **Eliminar** on an empty card or select it with the arrows and press Delete. ⌘Z undoes the last change.

For optional window images, click the eye in **Tus espacios → Activar vistas previas…** or use **Ajustes → Espacios → Mostrar el contenido de las ventanas**. Allow **AeroGrid** in System Settings → Privacy & Security → Screen & System Audio Recording. Reopen AeroGrid if macOS asks. Only AeroGrid needs this optional permission. Use **Volver a comprobar** after granting access or **Mostrar solo íconos** to turn previews off immediately.

Snapshots load when opening the map or holding a navigation gesture. The map and gesture panel reuse small images in memory for up to 15 seconds from capture. Turn off **Reutilizar miniaturas durante 15 segundos** in **Ajustes → Espacios** to discard them when the panel closes. Enlarged search images are never cached. No audio is captured. Use **Actualizar vistas previas** in the eye menu to refresh them. Search shows a larger snapshot of the selected result.

Right-click a window in the map or in search to choose **En mosaico**, **Flotante** or **Flotante por encima**. The same choices appear under the active app in the menu bar icon’s right-click menu. For overlapping windows use the card’s **Modo de ventana** submenu. A floating window leaves the split and can be moved or resized normally. Rejoining tries to restore its previous slot when the remaining panes are unchanged. Use ⌘Z in the map to undo a mode change.

**Flotante por encima** uses Screen Recording permission independently of map thumbnails. When another active app covers the pinned window, AeroGrid shows a live, silent view in the same position and leaves keyboard focus in the active app. Move the pointer over the view and rest it briefly to bring the original window forward, including keyboard focus. Quick clicks on native buttons, checkboxes and radio buttons can also operate the control directly when AeroGrid can verify it. A quick click on other content may only activate the window. Right-click the view before activation to unpin, or use the window menu in the map at any time. Protected content may be unavailable. The view stays on its own workspace, hides during navigation and does not override windows of the same app. Regular **Flotante** works without screen capture.

Press ⌘F in the organizer to search all displays by app, window title or space name. Use ↑ and ↓ to select a result, Return to open it, or Escape to return to the map. Right-click a normal space header and choose **Renombrar…** to give it a permanent name and keep its place when empty. **Usar nombre automático** switches the title back to the apps inside.

Click **+** to reserve a space, or drop a window on **+** to make a temporary one. Moving the last window out also removes its temporary card when the inventory confirms it is safe. Use **Conservar cuando quede vacío** in the card menu to keep it. Existing cards keep their previous behavior. Closing an app alone never triggers this removal.

- **General** shows service and input readiness, permission guidance and login controls.
- **Espacios** controls top-edge opening and its delay, display targeting and assignments.
- **Gestos** lets you test the saved bindings without navigating. Leaving the section or window ends the test. Enable **Saltar espacios vacíos al deslizar** to skip empty cards during swipes. They remain available in the organizer.
- **Avanzado** handles local diagnostics and configuration files. Review imports before saving with ⌘S.

For repeatable signed builds on a development Mac, see [local verification and installation](CONTRIBUTING.md#repeatable-local-checks).

## 🔄 Updates without Terminal

Right-click the AeroGrid menu bar icon. **Buscar actualizaciones…** checks for a newer published revision; **Actualizar AeroGrid…** downloads its source, builds it locally while you keep working, then installs and reopens both components. A small **↑** beside the icon signals an available update. Automatic checks run after launch and every six hours, and can be disabled in the same menu. Installation always requires your click.

Updates use the existing Swift and Python tools, preserve configuration and layouts, and keep backups. You can cancel during preparation; AeroGrid closes only once the build is ready. macOS can require renewed Accessibility approval for the rebuilt apps. An installation predating this updater needs one manual update to gain the menu. See [how updates work](docs/updates.es.md).

## 🔌 From ultrawide to laptop

With both displays connected, the overview keeps their spaces on separate boards. Three-finger navigation follows the active display; four-finger navigation coordinates both.

When the external display is disconnected, parallel layout groups become separate, reachable spaces in the laptop’s map. A group that was already stacked stays stacked. For example:

| On the ultrawide | On the laptop |
|---|---|
| Editor beside a terminal | One editor space + a neighboring terminal space |
| Editor beside two stacked terminals | One editor space + a neighboring space with both terminals stacked |

All destinations are accessible with normal gestures. Reconnecting restores groups whose membership and arrangement have stayed unchanged; edits made while disconnected are preserved. **Reunir grupo** lets you explicitly reunite a group.

<a id="project-status"></a>

## 🚧 Project status

AeroGrid is an experimental personal project. Core navigation, visual organization, multi-display scopes, dock/undock adaptation, and native fullscreen have been exercised on a MacBook with an ultrawide display. Automated tests cover the model, gesture recognition, backend extensions, and installer. This is not a guarantee across every Mac or macOS release.

Current limits:

- Previews are still images. Unavailable, protected or offscreen windows may show an icon or a blank image. The board loads up to 48 windows per panel. Search can preview any selected window individually.
- Dragging happens inside the overview. Dragging a real desktop window into the camera area is not implemented.
- Native fullscreen discovery and some gesture handling depend on private macOS APIs. System updates can affect them; a never-visited native fullscreen Space may need to be visited once.
- Independent native fullscreen navigation requires **Displays have separate Spaces** in macOS.
- Some interface labels are currently in Spanish. Apple Silicon has been tested; Intel hardware has not been physically verified.

## 📚 Documentation

| Guide | Covers |
|---|---|
| [Install on another Mac — español](BUILD-ON-ANOTHER-MAC.md) | Toolchain setup, local builds, permissions, and updates |
| [Recover a blocked map — español](docs/recovery.es.md) | Repair adapted-map conflicts on an existing installation, with backups |
| [Troubleshooting](docs/troubleshooting.md) | Accessibility, backend recovery, gesture conflicts, and uninstall |
| [Architecture](docs/architecture.md) | App, core model, window engine, and persisted state |
| [Development and testing](CONTRIBUTING.md) | Test commands and safe local development |
| [Upstream components](UPSTREAM.md) | Pinned revisions, fork changes, and original notices |
| [Demo source](demo/) | Opus animation, storyboard, and rendering instructions |

## 🙌 Credits and licensing

AeroGrid builds on [AeroSpace](https://github.com/nikitabobko/AeroSpace), adapts gesture input from [SwipeAeroSpace](https://github.com/MediosZ/SwipeAeroSpace), and uses [TOMLKit](https://github.com/python-poetry/tomlkit) to preserve configuration formatting. Their licenses and notices are retained in `vendor/`; see [third-party notices](THIRD_PARTY_NOTICES.md).

No project-wide license has been selected for AeroGrid’s original code yet. Public availability does not grant an additional reuse license. Third-party code and artwork retain their respective terms.
