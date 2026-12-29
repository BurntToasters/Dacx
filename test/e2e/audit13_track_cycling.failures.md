# Track shortcuts and the engine's own choice: failure modes

Written before the code, per AGENTS.md. The engine picks the first tracks by
itself, for example by language, and reports the choice only as "auto".

- M17.1 Subtitles off and on again (V) shows the first track instead of the one shown before.
- M17.2 The same happens with a subtitle file that the user added.
- M17.3 The first press of A selects the audio track that already plays.
- M17.4 The first press of J selects the subtitle track that is already shown.
- M17.5 When the engine does not answer, the shortcuts do nothing or throw.
- M17.6 When the engine chose no subtitles, the first press of V says "off" instead of showing one.
- M17.7 In a file without subtitles, V names a track that does not exist, or turns subtitles off for the next file.

Run: `flutter test test/e2e/audit13_track_cycling_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-track-cycling-report.json`.
