#!/bin/bash
# Builds a universal AU and its optional audition host. Writes only to build/.
set -euo pipefail
cd "$(dirname "$0")"
if [[ -x /Library/Developer/CommandLineTools/usr/bin/clang++ ]]; then
  tool_dir=/Library/Developer/CommandLineTools/usr/bin
  sdk=${SDKROOT:-/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk}
else
  tool_dir="$(dirname "$(xcrun --find clang++)")"
  sdk=${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}
fi
cxx="$tool_dir/clang++"
base=(-isysroot "$sdk" -mmacosx-version-min=12.0 -std=c++17 -O2 -Isrc -Wall -Wextra -Wno-unused-parameter)
frameworks=(-framework AppKit -framework AudioToolbox -framework AudioUnit -framework CoreMIDI -framework CoreAudio -framework UniformTypeIdentifiers)
# Plain staging names keep Finder metadata out of bundle signatures on iCloud Drive.
component="build/sealed-unit"
app="build/sealed-audition"
mkdir -p "$component/Contents/MacOS" "$component/Contents/Resources" "$app/Contents/MacOS" "$app/Contents/Resources" build/captures
cp src/Info.plist "$component/Contents/Info.plist"
cp src/Resources/StudioSteel.jpg "$component/Contents/Resources/StudioSteel.jpg"
cp host/Audition.icns "$app/Contents/Resources/Audition.icns"
cp host/Info.plist "$app/Contents/Info.plist"
for arch in arm64 x86_64; do
  "$cxx" "${base[@]}" -arch "$arch" -fobjc-arc -bundle -fvisibility=hidden src/Engine.cpp src/Plugin.mm src/Editor.mm "${frameworks[@]}" -o "build/plugin-$arch"
  "$cxx" "${base[@]}" -arch "$arch" -fobjc-arc host/Audition.mm "${frameworks[@]}" -o "build/audition-$arch"
done
"$tool_dir/lipo" -create build/plugin-arm64 build/plugin-x86_64 -output "$component/Contents/MacOS/TaktwerftW8"
"$tool_dir/lipo" -create build/audition-arm64 build/audition-x86_64 -output "$app/Contents/MacOS/Audition"
/usr/bin/plutil -lint "$component/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$component"
/usr/bin/ditto --norsrc --noextattr "$component" "$app/Contents/Resources/W8 Unit"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --strict "$component"
/usr/bin/codesign --verify --strict "$app"
/usr/bin/codesign --verify --strict "$app/Contents/Resources/W8 Unit"
/usr/bin/ditto --norsrc --noextattr "$component" "build/release/Taktwerft W8.component"
/usr/bin/ditto --norsrc --noextattr "$app" "build/release/Taktwerft W8 Audition.app"
"$cxx" "${base[@]}" src/Engine.cpp tests/engine_tests.cpp -o build/engine_tests
"$cxx" "${base[@]}" -fobjc-arc tests/host_tests.mm "${frameworks[@]}" -o build/host_tests
"$cxx" "${base[@]}" -fobjc-arc tests/editor_tests.mm "${frameworks[@]}" -o build/editor_tests
"$cxx" "${base[@]}" -fobjc-arc tests/dial_tests.mm "${frameworks[@]}" -o build/dial_tests
"$cxx" "${base[@]}" -Ihost -fobjc-arc tests/bridge.mm "${frameworks[@]}" -framework AVFoundation -o build/bridge_tests
"$cxx" "${base[@]}" -fobjc-arc tests/routing_tests.mm "${frameworks[@]}" -o build/routing_tests
"$cxx" "${base[@]}" -fobjc-arc tests/midi_file.mm "${frameworks[@]}" -o build/midi_file
echo "Built Taktwerft W8 and Audition in build/release/"
