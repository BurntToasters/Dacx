# System media controls out of step: failure modes

Written before the code, per AGENTS.md.

- M16.1 Turned on in the middle of a track, the controls show no title and no length.
- M16.2 Turned on in the middle of a track, the controls do not show whether it plays, or where.
- M16.3 Loop, shuffle, volume and speed stay at the defaults until the user changes them, after the start and after turning the controls on.
- M16.4 "Play" from the system with nothing loaded makes Dacx look like it plays.
- M16.5 Turned on with nothing loaded, the controls show an empty entry.
- M16.6 macOS: a source without a length keeps the length of the file before it. (Native code; not covered by the test below.)

Run: `flutter test test/e2e/audit13_media_resync_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-media-resync-report.json`.
