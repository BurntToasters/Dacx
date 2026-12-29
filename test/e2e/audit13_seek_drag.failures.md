# Interrupted seek bar drags: failure modes

Written before the code, per AGENTS.md.

- M13.1 The seek bar disappears during a drag, and the time stays frozen afterwards.
- M13.2 The next file loads during a drag, and its time stays at 00:00.
- M13.3 A normal drag follows playback instead of the pointer, or does not seek once on release.
- M13.4 Ending the drag while the bar is removed throws an error.
- M13.5 A drag that started in one file is released after the next file loaded, and seeks that file.

Run: `flutter test test/e2e/audit13_seek_drag_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-seek-drag-report.json`.
