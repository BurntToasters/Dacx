# Closing to the tray on Linux: failure modes

Written before the code, per AGENTS.md. Some desktops show no tray icons, and a
Flatpak may not register one. The tray plugin reports no error then. Dacx hid
its window anyway and kept playing with nothing to click.

- M30.1 The desktop has no tray, and the window is hidden.
- M30.2 The tray service runs but nothing shows its icons, and the window is hidden.
- M30.3 The icon was refused, as in a Flatpak, and the window is hidden.
- M30.4 There is no session bus, or it does not answer, and closing fails or hangs.
- M30.5 The tray works and the window is no longer hidden.
