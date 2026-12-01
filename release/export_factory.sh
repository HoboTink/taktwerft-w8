#!/bin/bash
# export_factory.sh path/to/Taktwerft.component path/to/source preset-output scratch-directory
set -euo pipefail
tool_root="$(cd "$(dirname "$0")" && pwd)"
if [[ "$#" -ne 4 ]]; then
  echo "Usage: export_factory.sh component source-root preset-output scratch-directory" >&2
  exit 2
fi
component="$(cd "$1" && pwd)"
source_root="$(cd "$2" && pwd)"
mkdir -p "$3" "$4"
destination="$(cd "$3" && pwd)"
build_dir="$(cd "$4" && pwd)"
if [[ -x /Library/Developer/CommandLineTools/usr/bin/clang++ ]]; then
  compiler=/Library/Developer/CommandLineTools/usr/bin/clang++
  sdk="${SDKROOT:-/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk}"
else
  compiler="$(xcrun --find clang++)"
  sdk="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
fi
"$compiler" -isysroot "$sdk" -std=c++17 -fobjc-arc -mmacosx-version-min=12.0 -O2 \
  -I"$source_root/host" -I"$source_root/src" "$tool_root/ExportFactory.mm" -framework AppKit \
  -framework AudioToolbox -framework AudioUnit -framework CoreAudio -framework CoreMIDI -o "$build_dir/export-factory"
"$build_dir/export-factory" "$component" "$destination"
