# Reopening the loaded file: failure modes

Written before the code, per AGENTS.md.

- M42.1 Choosing the paused file that is already loaded from Recents does nothing when Auto-play on file open is on.
- M42.2 Choosing the ended file that is already loaded from Recents does not play it from the start when Auto-play on file open is on.
- M42.3 With Auto-play on file open off, choosing the paused file that is already loaded starts it or reloads it.
- M42.4 Choosing the file that is already playing from Recents restarts it.
- M42.5 Choosing the same file while it is still opening pauses it or starts the open again.
- M42.6 Reopen Last on the paused or ended file that is already loaded does nothing when Auto-play on file open is on, restarts a playing file, or disturbs a file that is still opening.
- M42.7 A URL in Recents that is already loaded does not follow the same play, pause, ended and still-opening rules.

Run: `flutter test test/e2e/audit13_reopen_same_file_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-reopen-same-file-report.json`.
