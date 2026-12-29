# Mini player from a maximized window: failure modes

Written before the code, per AGENTS.md.

- M18.1 After the mini player, the window is maximized again, but Restore gives it the mini size.
- M18.2 The window is not maximized again, because the size is set last.
- M18.3 From a normal window, the size or place is not restored.
- M18.4 The size that is remembered is the maximized one, so Restore changes nothing.

Run: `flutter test test/e2e/audit13_mini_player_size_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-mini-player-size-report.json`.
