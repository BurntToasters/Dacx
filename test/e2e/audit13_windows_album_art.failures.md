# Windows media overlay album art: failure modes

Written before the code, per AGENTS.md. Dart sends a percent-encoded `file:`
URI. `RandomAccessStreamReference::CreateFromUri` does not accept that scheme,
so the overlay never shows a cover.

- M37.1 Album art never appears in the Windows media overlay.
- M37.2 A `file:` URI with percent-encoded or non-ASCII characters fails to load.
- M37.3 Loading the art keeps the file locked.
- M37.4 A file over 32 MB is read into memory.
- M37.5 When loading fails, the previous track's cover stays.
- M37.6 An unchanged `artUri` is read from disk again on later updates.
- M37.7 After `Clear()`, the same art does not load again.
- M37.8 After the thumbnail was cleared, the same art does not load again.
- M37.9 Loading art waits on a WinRT async call on the UI thread.

A hosted Windows runner may not offer GlobalSystemMediaTransportControlsSessionManager,
and those runners have no audio device, so CI does not play a file and read the
thumbnail back. The overlay check is not claimed as a pass.
