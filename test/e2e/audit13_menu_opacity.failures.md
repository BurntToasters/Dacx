# Menus with window blur: failure modes

Written before the code, per AGENTS.md.

- M15.1 With blur on, the controls below an open dropdown list show through it.
- M15.2 With blur on, the same happens with popup menus.
- M15.3 With blur off, the menu colors change.

Run: `flutter test test/e2e/audit13_menu_opacity_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-menu-opacity-report.json`.
