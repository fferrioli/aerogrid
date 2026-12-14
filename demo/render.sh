#!/bin/zsh
# Render documentation only. No app installation, screen recording or backend.
set -euo pipefail
cd "${0:A:h}/.."
command -v ffmpeg >/dev/null
mkdir -p demo/build docs/media
swift build --product AeroGrid
bin="$(swift build --show-bin-path)"
swiftc -swift-version 5 -parse-as-library -I "$bin/Modules" \
    -Xlinker -filelist -Xlinker "$bin/AeroGrid.product/Objects.LinkFileList" \
    demo/Scenes.swift -o demo/build/scenes
demo/build/scenes -AppleAccentColor 6
swiftc -O demo/Tour.swift -o demo/build/tour
demo/build/tour | ffmpeg -nostdin -loglevel error -y -f rawvideo -pixel_format rgba \
    -video_size 1440x810 -framerate 24 -i - -map_metadata -1 -an -c:v libx264 \
    -crf 16 -pix_fmt yuv420p -preset medium -movflags +faststart demo/build/aerogrid.mp4

# Use one palette for all frames so static text stays stable between cuts.
ffmpeg -nostdin -loglevel error -y -i demo/build/aerogrid.mp4 -filter_complex \
    "fps=10,scale=960:540:flags=lanczos,split[a][b];[a]palettegen=reserve_transparent=1[p];[b][p]paletteuse=dither=bayer:bayer_scale=3:diff_mode=rectangle" \
    -map_metadata -1 -loop 0 demo/build/aerogrid.gif
ffmpeg -nostdin -loglevel error -y -i demo/build/aerogrid.mp4 -frames:v 1 -q:v 2 -map_metadata -1 demo/build/poster.jpg

cp demo/build/{aerogrid.mp4,aerogrid.gif,poster.jpg} docs/media/
cp demo/build/selected.png docs/media/search.png
cp demo/build/gestures2.png docs/media/gestures.png
cp demo/build/map.png docs/media/map.png
