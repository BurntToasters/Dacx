# Removing queue items: failure modes

Written before the code, per AGENTS.md.

- M12.1 After Stop, removing the highlighted item starts the next one.
- M12.2 After Stop, "Remove missing" starts the next file when the highlighted one is gone.
- M12.3 While a file plays, removing it no longer moves on to the next one.
- M12.4 With the same file twice in the queue, "Remove missing" jumps to the wrong copy, so Next plays the wrong file.
- M12.5 When the highlighted file and files before it are gone, "Remove missing" skips files that still exist.

Run: `flutter test test/e2e/audit13_queue_removal_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-queue-removal-report.json`.
