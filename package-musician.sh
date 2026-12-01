#!/bin/bash
# Compile, check and generate the music and film first. This packages their outputs.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build/packages
stage=$(mktemp -d "$PWD/build/packages/musician.XXXXXX")
mkdir -p "$stage/base"
/usr/bin/ditto --norsrc --noextattr build/sealed-unit "$stage/base/Taktwerft W8.component"
/usr/bin/ditto --norsrc --noextattr build/sealed-audition "$stage/base/Taktwerft W8 Audition.app"
cp 'build/music/Relay Study.m4a' 'build/music/Relay Study.mid' "$stage/base/"
cp 'build/captures/Taktwerft W8.png' 'build/captures/Editing a track.png' "$stage/base/"
cp guide/Guide.html guide/Validation.txt "$stage/base/"
python3 release/package_musician.py --base "$stage/base" --session build/music --finish build/film \
    --routing 'guide/Logic check.html' --presets build/music --bridge build/bridge_tests \
    --work "$stage/work" --output "$stage/release"
printf 'Musician release is in %s/release/\n' "$stage"
