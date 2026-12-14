# AeroGrid in 20 seconds

[Watch the MP4](https://raw.githubusercontent.com/fferrioli/aerogrid/main/docs/media/aerogrid.mp4) · [Animated preview](../docs/media/aerogrid.gif) · [Step-by-step examples](../README.md#try-it)

| Time | Action |
| --- | --- |
| 0–5 s | Open **Tus espacios** to see seven spaces on Studio and one on MacBook. |
| 5–10 s | Drag Music onto the empty card in the lower left. |
| 10–15 s | Search for `Atlas` across both displays and press **↓** to preview the packing list in Notes. |
| 15–20 s | Use **Probar gestos** to compare a three-finger swipe with a four-finger swipe. |

## How the demo works

[Scenes.swift](Scenes.swift) renders the app's SwiftUI map, search and settings views offscreen. A preview model supplies two fictional displays, eight windows and hand-drawn thumbnails. All window titles, messages and documents come from the source file. Icons come from [assets/icons](assets/icons/). The renderer never records the desktop or requests Screen Recording.

[Tour.swift](Tour.swift) adds the landscape, captions, pointer and transitions. The drag changes the demo model and the gesture tester receives simulated swipes. These examples illustrate the interface. Physical trackpad and monitor behavior need separate testing.

## Regenerate the media

Use a macOS graphical session with the [build tools](../README.md#requirements) and FFmpeg with libx264. From the repository root, run the following command.

```sh
zsh demo/render.sh
```

The script builds the app's debug module and two standalone renderers. It writes intermediate frames to `demo/build/` and publishes the silent H.264 video, GIF, reduced-motion poster and three stills to [docs/media](../docs/media/). It runs without installing or starting the window manager.

Before committing, review the panels in `demo/build/` and all four chapters in the video. Check that only the fictional content is visible, that the pointer still lands on the right controls and that each caption matches the current UI.

<details>
<summary>Archived illustrated demo</summary>

The earlier 80-second animation, created with Claude Opus, shows a previous interface. The [storyboard](STORYBOARD.md), [offline player](AeroGrid-Demo-Opus.html) and [original video](https://github.com/fferrioli/aerogrid/blob/322a3ad47ee8ed92e2a1071d611cc5755942810e/docs/media/AeroGrid-Demo-Opus.mp4) remain available.

Requires Python 3, Node 22+, Google Chrome, and ffmpeg. No npm dependencies are needed. `CHROME` and `FFMPEG` environment variables override the macOS executable defaults in the renderer.

```sh
cd demo
python3 build.py
mkdir -p build
node render.mjs video build/AeroGrid-Demo-Opus.mp4
node render.mjs stills build/frames 25 42 68.5
```

</details>

Application artwork belongs to its respective owners. See [third-party notices](../THIRD_PARTY_NOTICES.md).
