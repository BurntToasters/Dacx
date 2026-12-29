# Audit 13: the queue with "Auto-play on file open" off

Written before the code, per AGENTS.md. The setting is about files that the
user opens. A queue that plays goes on; a paused one stays paused.

- M32.1 The queue stops after every item, because the next one is loaded paused.
- M32.2 Next or Previous during playback loads the item paused.
- M32.3 Next pressed twice quickly: the first load has already stopped the engine, so the second item stays paused.
- M32.4 Removing the playing item, or "Remove missing", loads the next item paused.
- M32.5 After a file that the engine cannot play, the next item stays paused.
- M32.6 A file that the user opens, or picks in the queue, starts by itself.
- M32.7 Next while paused, or after Stop, starts playback.
- M32.8 With the setting on, Next while paused no longer starts playback.

Accepted: dragging the seek bar of a paused file to its end counts as the end
of the item, so the next one plays, as with the setting on.

Run: `flutter test test/e2e/audit13_queue_autoplay_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-queue-autoplay-report.json`.
