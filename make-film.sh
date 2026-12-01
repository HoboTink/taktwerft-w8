#!/bin/bash
# Rebuild the performance and its captioned film from the actual AU editor.
set -euo pipefail
cd "$(dirname "$0")"
source support/extra-tools.sh
command -v ffmpeg >/dev/null
command -v ffprobe >/dev/null
python3 -c 'from PIL import Image, ImageDraw, ImageFont'
component="$PWD/build/release/Taktwerft W8.component"
preset="$PWD/build/music/Night Service.aupreset"
[[ -f "$preset" ]] || { echo 'Run ./build.sh and ./make-music.sh first.' >&2; exit 1; }
film="$PWD/build/film"
mkdir -p "$film"
"$w8_cxx" "${w8_flags[@]}" film/FilmCapture.mm "${w8_frameworks[@]}" -o "$film/capture"
"$film/capture" "$component" "$preset" "$film"
# The compositor places its generated backplates alongside its own working copy.
cp film/film.py "$film/compose.py"
python3 "$film/compose.py" --video "$film/editor.mp4" --audio "$film/performance.wav" --output "$film/Night Service.mp4"
cp 'film/Start Here.template' "$film/Start Here.template"
python3 film/finish_page.py "$film"
printf 'Generated %s/Night Service.mp4\n' "$film"
