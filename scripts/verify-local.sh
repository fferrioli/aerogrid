#!/bin/zsh
# Exercise the release products against synthetic desktops before touching a live session.
set -eu
cd "${0:A:h}/.."
if [[ $# -gt 1 || ( $# -eq 1 && "${1:-}" != --install ) ]]; then
    echo 'Usage: zsh scripts/verify-local.sh [--install]' >&2
    exit 2
fi
zsh scripts/build.sh
swift test
for suite in InstallerTests UpdateTests RecoveryTests LiveSmokeTests; do
    python3 -m unittest discover -s "Tests/$suite" -v
done
mkdir -p dist/verification
app=.build/release/AeroGrid
"$app" --verify-panel-lifecycle dist/verification/panels.json
"$app" --verify-status-menu dist/verification/menu.json
"$app" --render-organizer dist/verification/organizer.png
"$app" --render-organizer dist/verification/search.png --search
"$app" --render-organizer dist/verification/thumbnails.png --thumbnails
"$app" --render-organizer dist/verification/search-preview.png --search-preview
for page in general spaces gestures advanced guide; do
    "$app" --render-settings "$page" "dist/verification/$page.png"
done
if [[ ${1:-} == --install ]]; then
    python3 scripts/iterate.py
fi
