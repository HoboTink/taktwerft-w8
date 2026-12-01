# Source from the developer project root. These are build flags for the optional
# pattern-authoring and movie-capture executables. The AU build uses build.sh.
if [[ -x /Library/Developer/CommandLineTools/usr/bin/clang++ ]]; then
    w8_cxx=/Library/Developer/CommandLineTools/usr/bin/clang++
    w8_sdk=${SDKROOT:-/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk}
else
    w8_cxx=$(xcrun --find clang++)
    w8_sdk=${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}
fi
w8_flags=(-isysroot "$w8_sdk" -mmacosx-version-min=12.0 -std=c++17 -O2 -fobjc-arc -Isrc -Ihost)
w8_frameworks=(-framework AppKit -framework AudioToolbox -framework AudioUnit -framework CoreMIDI -framework CoreAudio)
