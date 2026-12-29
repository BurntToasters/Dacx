# Audit 13: closing to the menu bar on macOS

Written before the code, per AGENTS.md. With "Minimize to tray" on, the close
button hides the window. macOS then asks the app whether to quit, because no
window is left.

- M34.1 Dacx quits instead of staying in the menu bar.
- M34.2 A file opened from Finder while Dacx is hidden plays without a window.
- M34.3 Hiding a fullscreen window leaves an empty black space.
- M34.4 After M34.3 is fixed, the window comes back in fullscreen or not at all.
- M34.5 A menu command such as Preferences opens in the hidden window. (Native code; not covered by the test below.)
- M34.6 The window flashes at start, because a file that Dacx was started with shows it too early. (Not covered.)

Run on macOS: `flutter test -d macos integration_test/macos_tray_e2e_test.dart`.
Report: `test-results/e2e/macos/audit13-mac-tray-report.json`.
