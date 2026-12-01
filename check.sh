#!/bin/bash
# Run on a logged-in Mac with an audio output. All generated files stay under build/.
set -euo pipefail
cd "$(dirname "$0")"
component="$PWD/build/release/Taktwerft W8.component"
captures="$PWD/build/captures"
mkdir -p "$captures"
build/engine_tests
build/host_tests "$component" "$captures"
build/bridge_tests "$component"
build/routing_tests "$component"
build/editor_tests "$component" "$captures"
build/dial_tests "$component"
python3 support/export_midi.py "$captures/midi.tsv" "$captures/Relay Study.mid"
build/midi_file "$captures/Relay Study.mid"
"build/release/Taktwerft W8 Audition.app/Contents/MacOS/Audition" --check-audition
