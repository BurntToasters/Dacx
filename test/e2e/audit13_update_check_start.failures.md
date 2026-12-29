# Audit 13: starting the update check on Windows

Written before the code, per AGENTS.md. Before the first request, Windows
exports its certificate stores through PowerShell. That can take 10 s.

- M33.1 A slow certificate step uses up the 10 s of the request, so the check fails on a slow PC.
- M33.2 PowerShell runs at every start, although no check is due.
- M33.3 PowerShell runs although update checks are turned off.
- M33.4 A server that never answers no longer ends the check.
- M33.5 The check runs without the certificate step, so it fails behind a proxy that replaces certificates.

Run: `flutter test test/e2e/audit13_update_check_start_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-update-check-start-report.json`.
