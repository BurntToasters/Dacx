# Subtitles: failure modes

Written before the code, per AGENTS.md. The engine draws the subtitles, so this
needs the real libmpv and runs in the desktop integration test on Windows, macOS
and Linux.

- M6.1 Text subtitles are not drawn, for example because the bundled library finds no fonts.
- M6.2 The font size setting has no effect.
- M6.3 The vertical position setting has no effect.
- M6.4 The text or outline color differs from the chosen one.
- M6.5 The outline size setting has no effect.
- M6.6 Image subtitles (PGS) are not drawn.
- M6.7 Turning the advanced tools off keeps the custom look.
- M6.8 Saved screenshots start to contain subtitles.

Run: `integration_test/libmpv_contract_test.dart` (see docs/QA.md).
Report: `test-results/e2e/<os>/audit13-engine-subtitles-report.json`.
