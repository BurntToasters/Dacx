# Damaged settings file: failure modes

Written before the code, per AGENTS.md. Windows and Linux only; macOS keeps
settings in its own preferences system.

- M14.1 A settings file that is not valid UTF-8 (UTF-16, random bytes, JSON cut inside a character) stops Dacx from starting.
- M14.2 A file that is only locked or not readable counts as damaged, so good settings are moved aside.
- M14.3 The damaged file is deleted instead of kept next to the new one.

Run: `flutter test test/e2e/audit13_settings_file_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-settings-file-report.json`.
