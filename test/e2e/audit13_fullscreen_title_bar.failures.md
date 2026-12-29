# Title bar in fullscreen: failure modes

Written before the code, per AGENTS.md. Windows shows the title bar buttons in
fullscreen; Windows and macOS show the title area.

- M19.1 Minimize does nothing in fullscreen.
- M19.2 Maximize or Restore changes the window underneath instead of leaving fullscreen.
- M19.3 A double-click on the title area does the same.
- M19.4 Dragging the title area moves the fullscreen window.
- M19.5 In a normal window, one of these no longer works as before.
- M19.6 Close no longer closes in fullscreen.

Run: `flutter test test/e2e/audit13_fullscreen_title_bar_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-fullscreen-title-bar-report.json`.
