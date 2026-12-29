# Seek bar movement: failure modes

Written before the code, per AGENTS.md. The engine reports the position about
30 times a second. The bar moved only when the shown second changed, in jumps
that are easy to see in a song or a short clip.

- M24.1 In a short file the bar still jumps once a second.
- M24.2 Each small step rebuilds the whole player screen.
- M24.3 In a long film the bar is drawn again although it moves by less than a pixel.
- M24.4 During a drag the bar jumps back to the playing position or does not follow the pointer.
- M24.5 After a seek or in the next file the bar still shows the old position.
- M24.6 The bar of the mini player still jumps.
- M24.7 The time next to the bar is late, or a screen reader hears more than one change a second.

Run: `flutter test test/e2e/audit13_seek_smooth_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-seek-smooth-report.json`.
