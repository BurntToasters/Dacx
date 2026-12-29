# Linux media controls (MPRIS): failure modes

Written before the code, per AGENTS.md. GNOME Shell shows every player whose
CanPlay is true, so a player that always advertises play draws an empty Dacx
card with a dead Play button. Desktop panels that count time themselves stay
at a stale position when Seeked is never sent.

- M44.1 Normal playback looks like a seek, so Seeked would fire on every tick.
- M44.2 Pause or resume looks like a seek.
- M44.3 A playback-rate change looks like a seek.
- M44.4 A jump of more than about 1 s is not reported as a seek, or is reported more than once.
- M44.5 Starting a new track looks like a seek from the previous position.
- M44.6 With nothing loaded, CanPlay, CanPause, CanSeek, CanGoNext or CanGoPrevious is true, or CanQuit or CanRaise is false.
- M44.7 Publishing a track leaves those five false, or the change never reaches clients as PropertiesChanged.
- M44.8 Publishing the same track again sends PropertiesChanged for a Can* value that did not change.
- M44.9 After clear(), any of those five stays true.
- M44.10 While system media controls are off, any of those five stays true.
- M44.11 Turning the controls on in the middle of a track sets them true before the next published metadata, or leaves them false after it.
- M44.12 A seek while playing or paused does not emit Seeked once with the new position.
- M44.13 Playback, pause, resume or a rate change emits Seeked.
- M44.14 Starting a new track emits Seeked.

The seek rule in M44.1–M44.5 is plain logic and runs on every host. M44.6–
M44.14 need a private D-Bus server and run only on Linux, because the dbus
package can sign in only there.

Run: `flutter test test/e2e/audit13_mpris_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-mpris-report.json`.
