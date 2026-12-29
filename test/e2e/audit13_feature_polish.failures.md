# Feature audit: failure modes

Written before the code, per AGENTS.md.

Track pickers. After each open the engine picks tracks by itself and reports
only "auto". Its real choice is in `aid` and `sid`.

- M46.1 The audio picker marks no track although one plays.
- M46.2 The subtitle picker marks no track although one is shown, or does not mark "Off" when none is.
- M46.3 When the engine does not answer, the picker does not open.
- M46.4 The next file starts while the picker waits for the engine, and the picker opens for the old file.

Subtitles on and off. "Off" stays on for a file with the same tracks, but the
engine chooses again when the next file has other tracks.

- M46.5 After "off", the next file shows subtitles again, and the first press of V does not hide them.

Sleep timer. A Dart timer stands still while the computer sleeps, the clock does not.

- M46.6 The computer sleeps past the end: the timer shows zero after waking, but playback goes on.
- M46.7 The timer fires twice, once from the clock and once from the timer.
- M46.8 The clock is set back while the timer runs, and it never fires.

Equalizer.

- M46.9 The band label rounds half steps, so 0.5 and 1.0 both read "1 dB", or it shows "-0".
- M46.10 The longer label wraps or overflows in a small window.

Licences.

- M46.11 The licences page does not name mpv and FFmpeg, which Dacx ships.
- M46.12 Opening the page again lists them twice.

Run: `flutter test test/e2e/audit13_feature_polish_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-feature-polish-report.json`.
