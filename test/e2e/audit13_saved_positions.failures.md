# Saved positions: failure modes

Written before the code, per AGENTS.md. "Unreadable" means the file exists but a
read fails, for example while a virus scanner holds it.

- M4.1 One failed read while saving replaces the whole history with the new entry.
- M4.2 The same happens when only an access time is updated.
- M4.3 The position that was being saved is lost instead of written once the file can be read.
- M4.4 A damaged file (cut JSON, invalid UTF-8) blocks every later save.
- M4.5 A missing file counts as unreadable, so nothing is ever saved.
- M4.6 A failed read at startup is remembered: positions stay missing after the file is readable again.
- M4.7 The flush on exit does not finish while the file stays unreadable.

Run: `flutter test test/e2e/audit13_saved_positions_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-saved-positions-report.json`.
