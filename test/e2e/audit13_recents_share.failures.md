# Recent files on a share that does not answer: failure modes

Written before the code, per AGENTS.md. Checking whether a file on a dead network
share exists can take many seconds. Recents are checked at startup and on every
open, so the check is often still running when something else needs the list.

- M5.1 Closing Dacx waits for the check.
- M5.2 A file opened during the check is missing from the list after exit.
- M5.3 Reset waits for the check, or the check writes old entries back after the reset.
- M5.4 A file that was missing when the check started, and is opened during it, is removed.
- M5.5 Another Dacx window cannot save its list during the check (macOS lock).
- M5.6 Missing files are no longer removed once the check does answer.

Run: `flutter test test/e2e/audit13_recents_share_e2e_test.dart`. The share is
simulated: `PathProbe.holdForTesting` keeps the check from finishing.
Report: `test-results/e2e/<os>/audit13-recents-share-report.json`.
