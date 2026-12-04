# `npm run wc` failure modes

`npm run wc` runs `npm -> cmd /d /s /c -> powershell -NoExit -File
scripts/launch-vs-devshell.ps1`. Every process shares one console.

1. Ctrl+C on a running command reaches every process on the console. npm
   forwards it with `proc.kill('SIGINT')`, which on Windows terminates its
   direct `cmd.exe` child. The dev shell is a grandchild, so it survives, npm
   exits, and the outer shell resumes. Two interactive shells then read the
   same console, so keystrokes alternate between them until the SSH session
   closes.
2. The orphaned dev shell may also leave the console input mode that
   PSReadLine set, so the outer shell echoes or edits input incorrectly.
3. Ctrl+C at an idle dev-shell prompt is keyboard input to PSReadLine, not a
   signal. It must not close the dev shell.
4. A guard that exits on any Ctrl+C would end the dev shell when it was opened
   directly, without npm. Only the loss of the parent should end it.
5. The parent PID can already be gone or reused when the guard starts. A
   reused PID must not be watched, or the shell exits at a random time.
6. `exit` typed in the dev shell must still return status 0 through npm.
7. `Launch-VsDevShell.ps1` targets x86 when `-Arch` is omitted, so `wc`
   (x64) must pass `-Arch amd64 -HostArch amd64`.
8. Visual Studio may be BuildTools or a non-Community edition, installed
   under `Program Files (x86)`; a hardcoded Community path fails.
9. `cmd.exe` cannot use a UNC working directory, so `npm run wc` from a
   `\\Mac\...` share resolves `scripts/` against `C:\Windows`. Run it from a
   local clone.
