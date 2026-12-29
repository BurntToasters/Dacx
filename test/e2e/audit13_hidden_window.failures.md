# Hidden window controls: failure modes

Written before the code, per AGENTS.md.

- M41.1 While the window is hidden, Pause from the tray leaves the tray menu saying playing.
- M41.2 While the window is hidden, volume, loop, rate and shuffle commands from the system are ignored until the window is shown.
- M41.3 While the window is hidden, a track change leaves the window title on the old track.
- M41.4 While the window is visible, paused, and nothing is moving, a volume command from the system is not applied until a frame is drawn.
- M41.5 The tray or the window title is updated when nothing in that state changed.
- M41.6 While the window is hidden, a track change leaves the tray on the old track.

Run: `flutter test test/e2e/audit13_hidden_window_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-hidden-window-report.json`.
