# Seek bar positions: failure modes

Written before the code, per AGENTS.md. The slider's track starts and ends 24 px
inside the bar, so a mapping over the full width is wrong everywhere but the centre.

- M3.1 The time shown on hover differs from the time a click at the same spot seeks to.
- M3.2 A click on a chapter tick does not land on that chapter.
- M3.3 A marker or the A-B range is drawn beside the position it stands for.
- M3.4 The preview picture is requested for another time than the one shown.
- M3.5 The 24 px at each end show a time other than the start or the end.
- M3.6 A bar narrower than 48 px throws.

Run: `flutter test test/e2e/audit13_seek_bar_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-seek-bar-report.json`.
