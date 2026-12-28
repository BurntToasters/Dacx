# System media controls: failure modes

Written before the code, per AGENTS.md. "System controls" are the Windows media
overlay, macOS Now Playing and Linux MPRIS.

- M1.1 A pause soon after a position update never reaches the system controls: they stay at "Playing".
- M1.2 A resume soon after a pause never reaches them: they stay at "Paused".
- M1.3 The end of a file leaves them at "Playing".
- M1.4 Position updates during playback go out more often than every 400 ms.
- M1.5 A pause sends an update although system media controls are turned off.

Run: `flutter test test/e2e/audit13_media_controls_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-media-controls-report.json`.
