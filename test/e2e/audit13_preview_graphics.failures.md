# Seek preview and the graphics card: failure modes

Written before the code, per AGENTS.md. The seek preview has its own hidden
video player. The main player asks `HardwareAccelerationService` whether it may
draw with the graphics card. The preview did not ask. On a Mac without
accelerated OpenGL, such as a virtual machine, that stops the whole app.

- M25.1 The preview draws with the graphics card although this computer does not support it.
- M25.2 The preview draws or decodes with the graphics card although the setting is Off, or draws with it although the setting is Safe.
- M25.3 The preview no longer uses the graphics card where it may.
- M25.4 Without the graphics card, the preview shows no picture.
- M25.5 The preview uses the setting from the start of the app, not the current one.
