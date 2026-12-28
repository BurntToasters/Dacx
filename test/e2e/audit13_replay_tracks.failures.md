# Tracks after the end of a file: failure modes

Written before the code, per AGENTS.md. The engine keeps a finished file loaded,
and a replay does not list its tracks again. This needs the real libmpv, so it
runs in the desktop integration test on Windows, macOS and Linux.

- M2.1 At the end the track lists become empty: menu entries and album art disappear.
- M2.2 The lists stay empty after a replay.
- M2.3 The chosen subtitle track is reported as "auto" after the end.
- M2.4 Stop no longer empties the lists.
- M2.5 Tracks of the previous file are still listed after another file is opened.

Run: `integration_test/libmpv_contract_test.dart` (see docs/QA.md).
Report: `test-results/e2e/<os>/audit13-engine-tracks-report.json`.
