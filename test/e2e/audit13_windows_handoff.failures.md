# Windows open-file handoff: failure modes

Written before the code, per AGENTS.md. Only the process that owns the
singleton mutex may serve `\\.\pipe\run.rosie.dacx.openfile`. A second window
(`--new-instance`, or multi-instance mode) still registers the method and
event channels.

- M36.1 A `--new-instance` window also serves the open-file pipe, so a double-clicked file can open there instead of in the main window.
- M36.2 With two windows open, connecting to the pipe can reach a process other than the one that owns the mutex.
- M36.3 After the main window closes, a launch without arguments exits or never shows a window while a secondary window stays open.
- M36.4 After the main window closes, the remaining secondary window still serves the pipe.
- M36.5 Stopping the handoff in a process that never started the pipe fails.

Run on Windows: `powershell -File scripts/windows-handoff.e2e.ps1 -Exe <dacx.exe>`.
Report: `test-results/e2e/windows-latest/windows-handoff.json`.
