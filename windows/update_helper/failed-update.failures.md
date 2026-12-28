# Failed Windows update: failure modes

Written before the code, per AGENTS.md. A major upgrade removes the old version
and then installs the new one. By default the removal is finished before the
installation starts, so it is not undone when the installation fails.

- U1 The new version cannot be installed (full disk, blocked file, power loss) and the old version is already gone.
- U2 The old version is put back, but Dacx does not start again.
- U3 Neither version is left and nothing tells the user.
- U4 The message appears although a version is installed, for example after a cancelled UAC prompt.
- U5 The message opens behind other windows.
- U6 After a successful update, Installed apps lists Dacx twice.
- U7 An older MSI can be installed over a newer version.

Check by hand on Windows, with an older Dacx installed: run
`msiexec /i Dacx-Windows-x64.msi /qb` for the new version and press Cancel while
files are copied. The old version must still start (U1) and be listed once (U6).
