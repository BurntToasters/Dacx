# File → Open Recent after a file is opened: failure modes

Written before the code, per AGENTS.md. The macOS Open Recent menu is rebuilt
when the app becomes active or after Clear. A file opened while Dacx stays in
front does not appear until then. SettingsService notifies for every setting,
so native must hear only when the recent list itself changed.

- M35.1 A file opened while Dacx is in front is missing from File → Open Recent.
- M35.2 A setting other than the recent list tells native to rebuild the menu.
- M35.3 After the player is disposed, a later recents change still talks to native.
- M35.4 Windows or Linux send the Open Recent rebuild to native.

Run: `flutter test test/e2e/audit13_open_recent_e2e_test.dart`. The method
channel is mocked. On macOS the menu cases run; elsewhere only M35.4.
Report: `test-results/e2e/<os>/audit13-open-recent-report.json`.
