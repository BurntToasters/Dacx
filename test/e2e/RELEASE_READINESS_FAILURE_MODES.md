# Release-readiness regression cases

Written before implementation. Each E2E suite writes its audit report under
`test-results/e2e/<os>/`.

- M4.6: CLI UNC, quoted UNC, forward-slash UNC, file-URI UNC, device paths,
  and NUL-containing paths must be refused before any filesystem probe or
  player open. Include mixed separators and forward-slash device namespaces
  (`//./UNC/...`), not just literal backslash UNC. A refused network path must
  never initiate a stat.
- M43.1: actual Ctrl+, while a dialog covers the player must open Settings,
  rather than merely proving that a directly invoked button callback works.
- M43.5: covered players must ignore playback keys; repeated Settings
  shortcuts must not stack Settings routes or dismiss the underlying dialog.
- Native refresh: the macOS FFmpeg 6.0 exception must not silently satisfy
  release readiness when upstream records an unbackported RTSP security fix.
  Runtime compatibility may remain, but the packaged receipt must reject
  versions below the original 7.1 refresh floor for bundled macOS decoders;
  missing versions must also fail. Linux retains its distro-maintained policy,
  but release evidence must still include a nonempty running FFmpeg version.
- Beta metadata: this candidate must not advertise unreleased stable 1.1.0.
- Real window-mode verification must allow strict geometry on macOS/Linux,
  leave a phase receipt before native initialization, and preserve incomplete
  evidence if the desktop runner times out rather than reporting success.
