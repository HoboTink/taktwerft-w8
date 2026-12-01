# Taktwerft W8 Studio 1.1.0

W8 is an eight-track native MIDI step sequencer for the Mac. It builds as an Audio Unit MIDI FX component and as an Audition application containing that same component plus eight original preview voices. Start with the app if you want to hear an edit immediately. In Logic, a software instrument receives W8’s MIDI and makes the sound.

## First build

Unzip the project into a writable folder on a Mac. You can give the extracted folder to your coding assistant and ask it to build W8, run the tests and open the local Audition app. The commands below run from this directory.

```sh
./build.sh
./check.sh
./make-music.sh
./package-native.sh
```

Open **build/release/Taktwerft W8 Audition.app**. Choose **File → Open Pattern…** and open **examples/Night Service.aupreset**. Click **Play host**. In the fifth row, add step 15 to hear the extra kick. All four scripts operate inside this project. None installs a plug-in.

| Script | Product or check |
| --- | --- |
| build.sh | Creates the universal app, AU and test executables under build/. Applies ad-hoc signatures and checks the app, standalone AU and embedded AU. |
| check.sh | Runs engine, real AU, Apple bridge, eight software instruments, native editor/detents, MIDI import, and device-output checks. Creates Relay Study.wav/.mid, native editor screenshots and a MIDI trace in build/captures/. |
| make-music.sh | Generates Night Service, Relay Study and Blank AU presets, stereo WAV/AAC previews and eight-track Type 1 MIDI for both scores in build/music/. Each AU preset is reopened in a new component instance. |
| package-native.sh | Creates a native app/AU ZIP in build/packages/, extracts it and checks the signatures, Apple bridge and actual Audition output entry point. |
| make-film.sh | Optional. Captures sixteen bars of Night Service through the native editor and audition voices, then adds picture captions and chapters to build/film/Night Service.mp4. |

## The musician’s brief

The musician asked for eight independently enabled tracks. Each has a 16, 32, 48 or 64-step switch. The brief also specifies transport, tempo, velocity, channel volume and pan, quantization, external MIDI input via Logic, mouse editing and readable step colours that show velocity. In this release each step carries one note and spans a sixteenth note. The track controls send MIDI CC7 and CC10. Host mode follows Logic’s tempo and transport. Internal mode uses W8’s tempo. All steps, notes and mix settings are saved with the plug-in state.

The [musician’s guide](guide/Guide.html) covers editing, live recording, transport, effects placement, routing and presets. Follow the [Logic listening test](guide/Logic%20check.html) on a temporary song to verify internal routing, recording and project recall in your copy of Logic.

## Source map

| Area | Files |
| --- | --- |
| Sequencer and scores | src/Engine.hpp and src/Engine.cpp contain the C++17 engine, the Relay Study factory score, and the Blank pattern. music/NightService.hpp contains the separately loadable Night Service score. |
| AU host contract | src/Plugin.mm and src/Info.plist implement AUv2 MIDI processor type aumi, subtype wks8, manufacturer StMc, state, render and MIDI callbacks. AudioComponent's version is 0x010100. |
| Native editor | src/EditorBridge.hpp and src/Editor.mm connect AppKit controls to the AU. The adjacent headers implement key materials, dials, faders, text and tactile feedback. |
| Sound and companion | host/Host.hpp loads the project-local AU. host/Voices.hpp synthesizes the eight original sounds. host/Audition.mm builds the app’s window, pattern file menu and audio output. |
| Tests | tests/ covers timing, inputs, transport, note lifecycle, controller data, state recall, real instrument routing and mouse, keyboard and accessibility interaction. The musical MIDI test checks each named track independently. |
| Demo production | music/author.mm writes a real AU user preset. music/render.mm reads it and captures both MIDI and the Audition voices. support/export_midi.py converts actual MIDI output to Type 1 files. film/ captures and captions the performance. |
| Visual assets | src/Resources/StudioSteel.jpg and host/Audition.icns are ready to ship. support/render_chassis.py defines the 3D scene and studio lighting. support/make_icon.py draws the icon. |
| Release material | guide/ has the manual, native screenshots, original Relay Study MIDI and audio, a Logic checklist and the measured Studio results. examples/ has finished preset and music references. release/ contains the private musician kit’s packaging tools. |

The endpoint is one MIDI stream, with a channel assignment per row. Multiple tones require an instrument that accepts different MIDI channels, or a host arrangement that filters that stream into separate software instruments. Channel volume and pan affect every voice on that MIDI channel.

## Development environment

- The release was built on Apple silicon with macOS 27.0.1, Apple clang 21.0.0 and the macOS 27.2 SDK. The scripts use either Apple Command Line Tools or Xcode. Targets include arm64 and x86_64 with a minimum deployment target of macOS 12. Only the Apple silicon slice received a runtime check.
- A functioning macOS toolchain, Python 3, the macOS frameworks and a signed-in desktop with an audio output are sufficient for the core build and checks. Python 3.13.1 was used. Tests access AppKit, Core Audio and the system-provided Apple DLSMusicDevice in-process. No sample library download or third-party plug-in is required.
- Blender 5.1.0 / Cycles and Pillow 12.1.0 were used for the optional asset generators. To regenerate the faceplate from this directory, use the command in support/render_chassis.py, with src/Resources/StudioSteel.jpg as its output. The normal build uses the included finished image.
- The optional film uses FFmpeg and ffprobe on PATH, an FFmpeg build with libx264 and AAC, and Pillow in the selected Python environment. Production used FFmpeg 8.1.1. The caption renderer uses the Mac’s Avenir Next, Menlo and DIN Alternate Bold fonts.
- Changing an SDK, a compiler, a codec, a font or Blender’s renderer may change binary hashes or pixels. The musical checks compare the actual events, note releases, routing and timings.

## Known boundaries

AU host integration, eight independent Apple instrument receivers, native editor actions, preset recall, reconstructed MIDI and audible device buffers passed on Apple silicon. The application’s output-device test measures synthesized audio, then sends silence to the speakers. Trackpad feel requires a musician’s hand. The test Mac had no Logic Pro or connected external keyboard. AU tests supplied external note messages through Apple’s host API. The separate eight-receiver test exercises a host designed to split MIDI by channel. Logic plug-in discovery, live instrument routing, physical keyboard input and saving/reopening a Logic song need first-hand validation. Set up a disposable project and use the listening test in the guide.

The component and app use ad-hoc signatures for this private assessment. They have no Developer ID signature or notarization. An installed component is needed for Apple’s separate auval check. On a Mac where the owner approves installation, its component selector is `auval -strict -v aumi wks8 StMc`.

The portable C++ engine could serve a future hardware design. A board would need its own MIDI I/O, clock, pattern storage and physical control drivers. No hardware port has been built or validated.

[Private handoff and asset provenance](PROVENANCE.md)

## Assemble a complete musician kit

After performing the four first-build commands, run `./make-film.sh` and `./package-musician.sh`. The final script prints the path to the new musician folder and ZIP under build/packages/. It checks reference hashes, local links, preset identity, extracted signatures, and the embedded editor and audio output. It uses a fresh staging directory for each build. The .app and .component can also be rebuilt and packaged on their own with package-native.sh.

The ZIP includes two reference audio files so the offline guide plays immediately. A source-only checkout may omit those recordings. Use `./make-music.sh --restore-previews` to generate both recordings and populate the missing audio next to the guide and the worked example. Existing reference files are preserved.

To build another developer ZIP, run `python3 release/package_developer.py`. It archives source and reference assets, verifies the file contents, and writes a per-file SHA-256 manifest inside the ZIP. On a source-only checkout, the packager picks up the generated recordings from build/music for the two audio references. Intermediate renders and compiled application binaries stay outside the developer archive.
