#!/bin/bash
# Run from anywhere on macOS with Xcode command line tools, python3 and ffmpeg.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=build/iTalkPromo
mkdir -p "$work"
# Use the production icon's gradient behind the moving eyes. Animate the eyes separately.
sed '/^let cloud = /,$d' scripts/render-app-icon.swift > "$work/main.swift"
cat scripts/promo/Intro.swift >> "$work/main.swift"
swiftc -module-cache-path build/dd-codex/ModuleCache.noindex -O "$work/main.swift" -o "$work/intro"
python3 scripts/promo/score.py "$work/notes.wav"
for layout in "${@:-portrait}"; do
  if [[ "$layout" == portrait ]]; then res=1080x1920; else res=1920x1080; fi
  "$work/intro" "$layout" | ffmpeg -hide_banner -loglevel error -y -f rawvideo -pix_fmt bgra -s "$res" -framerate 60 -i - -i "$work/notes.wav" \
   -vf 'scale=out_color_matrix=bt709:out_range=tv,format=yuv420p' -colorspace bt709 -color_primaries bt709 -color_trc bt709 \
   -c:v libx264 -preset fast -crf 14 -c:a aac -b:a 256k -movflags +faststart "$work/iTalk-Intro-$res.mp4"
done
