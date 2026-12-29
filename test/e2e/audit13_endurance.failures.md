# Long use: failure modes

Written before the test, per AGENTS.md. Each part warms up first, then
compares the middle of the run with its end, so one-time costs do not count.

- M45.1 Every file that opens leaves memory behind (video, cover art, audio).
- M45.2 Every file that opens leaves an open file or a thread behind.
- M45.3 Seek previews leave a hidden player, memory, a file or a thread behind when the source changes or previews turn off.
- M45.4 Closing and rebuilding the player screen leaves its engine, listeners or memory behind.
- M45.5 Many seeks and pauses in one file make memory grow.
- M45.6 After all of that, the player no longer opens or plays a file.
- M45.7 An error reaches the user or the framework during the run.

Run on macOS or Linux with `DACX_E2E_MEDIA` set to a folder of media files:
`fvm flutter test integration_test/endurance_e2e_test.dart -d macos`.
On macOS the app sandbox can read a folder inside `~/Movies`.
`DACX_E2E_CYCLES` sets the length (default 200 opens). With fewer than 200, M45.4
can fail falsely because the engine still starts its first threads.
The log has every sample and the report on lines that start with `ENDURANCE`.
