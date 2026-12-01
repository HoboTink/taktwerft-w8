#!/bin/bash
# Generates three AU presets, the two playable MIDI files and two stereo recordings.
set -euo pipefail
cd "$(dirname "$0")"
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != "--restore-previews" ) ]]; then
    echo 'Usage: ./make-music.sh [--restore-previews]' >&2
    exit 2
fi
source support/extra-tools.sh
component="$PWD/build/release/Taktwerft W8.component"
music="$PWD/build/music"
mkdir -p "$music"
[[ -f "$component/Contents/MacOS/TaktwerftW8" ]] || { echo 'Run ./build.sh first.' >&2; exit 1; }
"$w8_cxx" "${w8_flags[@]}" music/author.mm "${w8_frameworks[@]}" -o "$music/author"
"$w8_cxx" "${w8_flags[@]}" music/render.mm "${w8_frameworks[@]}" -o "$music/render"
"$music/author" "$component" "$music/Night Service.aupreset"
"$music/render" "$component" "$music"
python3 support/export_midi.py "$music/events.tsv" "$music/Night Service.mid" --title 'Night Service'
build/midi_file "$music/Night Service.mid" --night-service
# host_tests captures Relay Study from the component through its MIDI output.
build/host_tests "$component" "$music"
python3 support/export_midi.py "$music/midi.tsv" "$music/Relay Study.mid"
build/midi_file "$music/Relay Study.mid"
"$w8_cxx" "${w8_flags[@]}" release/ExportFactory.mm "${w8_frameworks[@]}" -o "$music/export_factory"
"$music/export_factory" "$component" "$music"
for score in 'Night Service' 'Relay Study'; do
    converted=$(mktemp -d "$music/audio.XXXXXX")
    /usr/bin/afconvert -f m4af -d aac -b 256000 "$music/$score.wav" "$converted/$score.m4a"
    mv "$converted/$score.m4a" "$music/$score.m4a"
    rmdir "$converted"
done
if [[ ${1:-} == "--restore-previews" ]]; then
    # BSD cp -n returns a failure status when a destination already exists.
    for name in 'guide/Relay Study.m4a' 'examples/Night Service.m4a'; do
        if [[ ! -e "$name" ]]; then
            cp -n "$music/${name##*/}" "$name" || [[ -f "$name" ]]
        fi
    done
fi
printf 'Music files are in %s\n' "$music"
