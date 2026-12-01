# W8 Studio development

This is a private development copy of the native macOS W8 sequencer. Read README.md first. Treat the musician’s brief there and any subsequent directions from its owner as the product requirements.

- The product entry points are the AUv2 MIDI FX bundle and the optional Audition app. Audition loads its own bundled copy of the same AU. Keep the component identity and preset format compatible when editing them. Preserve all 512 steps, including steps on hidden pages.
- Keep UI work off the audio render thread. The render path must produce sample-offset MIDI, release notes on transport changes and avoid allocations or blocking. For host or engine changes, run the relevant integration checks.
- Build with build.sh and exercise check.sh from this folder. Outputs belong in build/. Use make-music.sh after editing either score. The two shipped MIDI files, presets and editable scores are local references for comparison.
- Check all facts about Logic against Apple’s documentation and first-hand results. Ask before installing plug-ins, touching live Logic projects, changing system settings or distributing the work.
