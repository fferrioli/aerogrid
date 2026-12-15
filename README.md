<div align="center">

# AeroGrid

**A visual window manager for Mac.** Arrange windows on a map, swipe between spaces, and search across displays.

[**Install**](#build-and-install) · [**Agent prompt**](#install-with-an-agent) · [**Instalación en español**](BUILD-ON-ANOTHER-MAC.md) · [Examples](#try-it) · [Update](#update) · [Troubleshooting](docs/troubleshooting.md)

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/media/poster.jpg">
  <img src="docs/media/aerogrid.gif" width="960" alt="AeroGrid’s map, moving Music to an empty space, finding an Atlas note on another screen, and testing a four-finger swipe.">
</picture>

[Watch the 20-second demo (MP4)](https://raw.githubusercontent.com/fferrioli/aerogrid/main/docs/media/aerogrid.mp4) · [Still images](#try-it) · [How the demo is made](demo/)

</div>

## Build and install

For a first install, [copy the agent prompt](#install-with-an-agent) or follow the steps below on the Mac where you'll use AeroGrid. Already installed? [Update from the menu bar](#update).

<a id="requirements"></a>

**Check Swift first.** The app runs on macOS 14+, but building AeroGrid and its bundled window engine requires **Swift 6.2 or later** and a compatible macOS SDK. Run this in Terminal.

```sh
swift --version
```

Look for `Apple Swift version 6.2` or newer. Ignore the separate `swift-driver` number. **Seeing 6.0, 6.1 or an error?** [Fix Swift before continuing](#fix-a-swift-version-error).

You'll also need **Python 3.9+**, Git and internet access. A mouse works for the map. Swipes require a multitouch trackpad.

<details>
<summary>Check macOS, Git, Python and the SDK</summary>

```sh
sw_vers -productVersion
git --version
python3 --version
xcrun --sdk macosx --show-sdk-version
```

</details>

### 1. Quit other window managers

Quit AeroSpace if it's running. AeroGrid installs its own backend in `~/Applications`, backs up existing configuration and preserves unrelated window rules. You don't need `sudo` or a paid Apple Developer account.

<details>
<summary>Optional · Keep Accessibility permission across updates</summary>

The default ad-hoc signature changes on each rebuild, so macOS may ask for permission again. To reuse a local signing identity, insert `python3 scripts/setup-signing.py &&` just before the `python3 scripts/install.py` line below. This creates a self-signed identity in your login keychain. Approve both apps once after the first signed install.

</details>

### 2. Paste this block into Terminal

```sh
mkdir -p "$HOME/Developer" &&
cd "$HOME/Developer" &&
git clone https://github.com/fferrioli/aerogrid.git &&
cd aerogrid &&
zsh scripts/build.sh &&
python3 scripts/install.py &&
open "$HOME/Applications/AeroGrid.app"
```

The first build downloads dependencies. When it finishes, look for the **grid icon in the menu bar**.

### 3. Allow both apps to manage windows

Open **System Settings → Privacy & Security → Accessibility**. Enable **AeroGrid** and **AeroGrid Backend**. If either is missing, click **+**, press **⇧⌘G**, and enter `~/Applications`.

Right-click the grid icon and choose **Recuperar**. Then click the icon once. **Tus espacios** should show your windows. [Can't see them?](docs/troubleshooting.md#check-readiness)

> **Window previews are optional.** The map works with icons. To see window contents, click the eye in **Tus espacios → Activar vistas previas…** and allow Screen Recording for **AeroGrid** only. Reopen the app if prompted. Choose **Mostrar solo íconos** to switch back.

## Try it

The examples use fictional windows. Follow along with your own apps. Menu names match the Spanish labels in AeroGrid.

### Move a window to an empty space

Click the grid icon. Drag **Music** from its card to the empty space at the bottom left, or drop it on **+** to create a temporary space. Move the last window out of a temporary space and its card disappears. **⌘Z** undoes the move.

[![Studio display with seven spaces, including Music, an empty card, and a Terminal and Numbers split](docs/media/map.png)](docs/media/map.png)

| To do this | In **Tus espacios** |
| --- | --- |
| Split or stack windows | Drop on a window's edge to split, or its center to stack. |
| Move a whole space | Drag the card header. Its windows stay together. |
| Move between monitors | Choose **Todas** with **⌘0**, then drag a window between boards. |
| Float a calculator | Right-click the window and choose **Flotante**. Choose **En mosaico** to put it back. |
| Remove an empty card | Click **Eliminar**, or select it with the arrow keys and press **Delete**. |

### Find a window on another screen

Press **⌘F** and type part of a window title. In this example, `Atlas` finds a Safari page on Studio and a packing list on MacBook. Press **↓** to preview the note and **Return** to open it on its own display.

[![Atlas search results on Studio and MacBook with the Notes packing list selected](docs/media/search.png)](docs/media/search.png)

### Test a swipe without moving windows

Right-click the grid icon and open **Ajustes → Gestos → Probar gestos**. Swipe in any direction. The panel shows the recognized gesture and its target. Choose **Finalizar prueba** when you're done.

[![Gesture test recognizing four fingers moving right and targeting all connected displays](docs/media/gestures.png)](docs/media/gestures.png)

By default, **three fingers** move the display under the pointer and **four fingers** move all displays together. Keep contact and continue swiping to explore. Lift to open the selection, or return to the starting space before lifting to cancel. [Resolve conflicts with macOS gestures](docs/troubleshooting.md#mission-control-opens-or-gestures-conflict).

## Update

Right-click the menu bar icon and choose **Buscar actualizaciones…**. When you see **↑**, choose **Actualizar AeroGrid…**. AeroGrid downloads the latest published source from `main`, builds it locally and reopens both apps. Your settings and layouts are preserved. Keep the build tools installed. By default, AeroGrid checks every six hours and waits for your confirmation before installing.

[Update details in Spanish](docs/updates.es.md) · [Uninstall](docs/troubleshooting.md#uninstall)

## Install with an agent

Paste this into a coding agent that can run Terminal commands **on your Mac**. You'll still approve macOS prompts yourself. [Prompt en español](BUILD-ON-ANOTHER-MAC.md#instalar-con-un-agente).

```text
Install AeroGrid on this Mac from https://github.com/fferrioli/aerogrid.git
using the published main branch. Follow its README. Perform the installation
and verify it. Preserve my files, settings, window layouts and backups.

Check macOS 14+, Git, Python 3.9+ and the macOS SDK. Compare the output
of swift --version and xcrun swift --version. Both packages need Swift 6.2+.
Select compatible Apple tools for this shell or help me install them.
Recheck before building. If blocked, report the exact versions and next step.
Keep Package.swift, global developer settings and macOS protections intact.
Ask before upgrading macOS.

Resume a clean, verified checkout or clone into a new folder. Run
zsh scripts/build.sh and continue only if it succeeds. Ensure other window
managers and both AeroGrid apps have quit normally before running
python3 scripts/install.py. Then open "$HOME/Applications/AeroGrid.app".

Guide me through granting Accessibility to AeroGrid and AeroGrid Backend
and choosing Recuperar. Keep screen recording optional. Run
"$HOME/.local/bin/aerogrid" --health and verify accessibilityGranted,
backendReady and gestureInputReady are true. Resume after any user approvals.
Never ask me to paste a password.
```

## Fix a Swift version error

If the build says `is using Swift tools version 6.2.0` and reports an older installed version, keep your existing download. Pick the case that matches your Mac.

| What you see | What to do |
| --- | --- |
| Developer tools are missing | Run `xcode-select --install`, finish [Apple's installer](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools/) and check `swift --version` again. |
| Swift is older than 6.2, or the tools are “already installed” | Open **System Settings → General → Software Update** and look for **Command Line Tools for Xcode**. If you use full Xcode, update it and open it once to finish setup. |
| No compatible update appears | Check [Apple's compatibility table](https://developer.apple.com/xcode/system-requirements). For example, Xcode 26 includes Swift 6.2 and requires macOS 15.6 or later. A Mac that can run AeroGrid may need a macOS update to build it. |

**Already installed newer tools?** If `swift --version` and `xcrun swift --version` disagree, another copy of Swift may be taking priority. Check the selected tools and the location of Swift.

```sh
xcode-select -p
command -v swift
xcrun swift --version
```

If the newer tools are in `/Applications/Xcode.app`, use the block below. For standalone Command Line Tools, replace the first path with `/Library/Developer/CommandLineTools`. This [selects the tools for this Terminal session](https://developer.apple.com/documentation/xcode/configuring-command-line-tools-settings/) and puts Apple's Swift ahead of other copies.

```sh
export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
export PATH="/usr/bin:$PATH"
swift --version
xcrun --sdk macosx --show-sdk-version
```

Once Swift is **6.2+** and the SDK check prints a version, continue in the **same Terminal window**. For a fresh install, [start at step 1](#1-quit-other-window-managers). If the earlier build failed after cloning, quit other window managers and resume from the existing folder.

```sh
cd "$HOME/Developer/aerogrid" &&
zsh scripts/build.sh &&
python3 scripts/install.py &&
open "$HOME/Applications/AeroGrid.app"
```

Then [enable Accessibility](#3-allow-both-apps-to-manage-windows). Menu updates use the Mac's default tools. If only Terminal works, check **Xcode → Settings → Locations → Command Line Tools** before updating from the menu.

## Learn more

- [Window previews, floating windows, setups and multiple displays](docs/using-aerogrid.md)
- [Troubleshooting](docs/troubleshooting.md) · [Recover a blocked map in Spanish](docs/recovery.es.md)
- [Architecture](docs/architecture.md) · [Build and test](CONTRIBUTING.md) · [Bundled engine](UPSTREAM.md)

<a id="project-status"></a>

**Experimental software.** Tested on Apple Silicon. Intel hardware remains unverified. Native fullscreen and trackpad support use private macOS APIs that can change with system updates. Independent fullscreen navigation requires **Displays have separate Spaces**. Local builds are not notarized.

AeroGrid builds on [AeroSpace](https://github.com/nikitabobko/AeroSpace), adapts gesture input from [SwipeAeroSpace](https://github.com/MediosZ/SwipeAeroSpace) and uses [TOMLKit](https://github.com/python-poetry/tomlkit). See [third-party notices](THIRD_PARTY_NOTICES.md). No project-wide license has been selected for AeroGrid's original code. Public availability grants no additional reuse license.
