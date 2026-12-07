# Audit 12 failure modes

Written before the code, per AGENTS.md.


## P1 `paths`
- M1.1 `/\host\share\a.mp3`, `\/host/share/a.mp3` or `/\/host` is not UNC.
- M1.2 `//./pipe/x` or `\\.\pipe\x` passes `isUnsafeOpenPath`, with or without `allowUnc`.
- M1.3 `///usr/a.mp3`, `/usr/a.mp3`, `C:\a.mp3` or `//` becomes UNC.
- M1.4 `M3uPlaylist.parse`, `DropPathBatchPolicy(windows: true)` or `validateRequest(origin: forwarded)` accepts an M1.1 path.

## P2 `shortcuts`
- M2.1 Alt+F or Alt+Space triggers a default action; a custom `Alt+F` binding stops working.
- M2.2 During key capture, Ctrl+, opens Settings or any player action runs.
- M2.3 Tab or Enter is recorded as a binding; Save cannot be reached by keyboard.
- M2.4 F1 or `?` is recorded; `keyCaptureReserved` is not shown.
- M2.5 `displayHint` ignores a custom binding, or returns `Ctrl+` on macOS.
- M2.6 `captureInProgress` stays true after the dialog closes (Save, Cancel, Escape).

## P3 `settings`
- M3.1 A stored value of the wrong type (`volume: "x"`, `recent_files: [..]`, `auto_play: 1`) throws from a getter instead of giving the default.
- M3.2 `volume: 100` (JSON int) does not read as 100.0.
- M3.3 A direct `_prefs.getBool/getInt/getDouble/getString/getStringList(` remains in `settings_service.dart` or its parts.
- M3.4 Two stores on one folder: a write by B removes a key A wrote after B started.
- M3.5 After A writes and B calls `refreshFromDisk`, B does not see A's recents.
- M3.6 A crash between temp write and rename leaves a partial `shared_preferences.json`; a temp file is left behind after a normal write.
- M3.7 An undecodable file does not raise `FormatException` on load; a zero-length file throws.
- M3.8 Ten writes issued without awaiting land in a different order, or one is lost.
- M3.9 The store changes the file name, key prefix or value encoding (a file written by the old plugin does not load).
- M3.10 `volumeBeforeMute` is not persisted, is not cleared by `resetAll`, or reads outside 1 to 100.

Known limit: a window that stays unfocused can still drop a recents or marker entry another window added since its last focus; other keys are never overwritten.

## P4 `error-log`
- M4.1 1200 identical errors write more than two lines; the first error is rotated out.
- M4.2 A different error after repeats does not get the `repeated N more times` line first.
- M4.3 `clearStoredErrors` leaves `errors.log` or `errors.log.1`, or clears in-memory entries.

## P5 `updater`
- M5.1 macOS update from a bundle outside `/Applications/Dacx.app` calls the helper or exits.
- M5.2 The dialog for `notInApplications` lacks the message or the manual-download action.
- M5.3 The bootstrap command line does not start with `powershell.exe`, or `-NoProfile` is not the second token.
- M5.4 A waited bootstrap with no exit code reports `spawned`.
- M5.5 After a manifest, checksum or signature failure the MSI is still in the update cache.
- M5.6 `decide` throws for `{"target_version": 110}`.

## P6a signer (`scripts/gpg-sign.failures.md`)
1. No draft for the tag: a release is created. 2. The draft is on page 2: not found.
3. The tag is a published release: assets are uploaded without `--allow-published`.
4. A stray `old.zip` under `build/` is signed or uploaded. 5. An expected asset is missing: silent success.

## P6b formats (`scripts/format-registration.failures.md`)
1. An extension in the Dart sets is missing from `package-release.js`, `Info.plist` or a `.desktop` file.
2. `Info.plist` no longer lints. 3. The metainfo still mentions deb or rpm. 4. The two `.desktop` MIME lists differ.

## P7 native (review-only)
- M7.1 A second launch cannot foreground the primary when its title is not `Dacx`.
- M7.2 A window of another Flutter app is foregrounded. M7.3 The payload is not sent when no window is found.
- M7.4 A removed jump-list item is re-added; an `AppendCategory` failure returns true.
- M7.5 Two forced-unique launches get the same application id. M7.6 Closing a playing second window leaves the sleep assertion held.

## P8 `load`
- M8.1 A local `.m3u8` with plain entries reaches mpv instead of the queue; an HLS `.m3u8` (`#EXT-X-`) is imported as a queue.
- M8.2 A file named `.mp4` that starts with `#EXTM3U` is opened by mpv.
- M8.3 An unsafe entry inside a plain `.m3u8` reaches the queue.
  A relative entry such as `Re: Intro.mp3` is dropped from an imported playlist.
- M8.4 A folder scan that ends after another file started replaces the queue or starts playback.
- M8.5 Two overlapping scans both apply. M8.6 A slow scan shows no message.
- M8.7 Saving a queue with a UNC item reports plain "saved".
- M8.8 Open With on the playing file resumes at the old position instead of 0.

## P9 `transport`
- M9.1 Volume 20, mute, restart, unmute gives 100. M9.2 Unmute with no stored value does not give 100.
- M9.3 Tapping a queue row whose load fails leaves the index on that row; a successful tap is rolled back.
- M9.4 Subtitle track 3, off, on selects another track. M9.5 The remembered track is gone: nothing is selected.
- M9.6 Next chapter on the last chapter seeks or shows an OSD; previous chapter stops working.
- M9.7 `stepChapter` throws when chapters shrink during its awaits.
- M9.8 Remove button or drag handle is smaller than 24x24.
- M9.9 Seek preview: `_loadedPath` names a file other than the one opened last.

## P10 `shell`
- M10.1 With the More menu open, Arrow Down changes volume, Space toggles playback or F toggles fullscreen. M10.2 After the menu closes, shortcuts stay blocked.
- M10.3 F, then mini-player, then exit restores the fullscreen bounds.
- M10.4 A single click on a title bar window button waits for the double-tap timeout; a double-click on Close maximises. M10.5 Double-click on the title area no longer maximises; drag no longer moves the window.
- M10.6 For an untagged file the title bar, audio card or mini-player title contains the extension, or differs from the OSD title. M10.7 A tagged file no longer shows its tag title. M10.8 The media-session title changed.

## P11 `widgets`
- M11.1 The same OSD message sent twice with different tokens shows once. M11.2 A rebuild with the same token re-shows it.
- M11.3 Equalizer overflows at 480x320, 900x320 or text scale 2.0; Reset or Close is not hittable.
- M11.4 At 960x600 with 5 recents the tip Dismiss button is not fully inside the viewport; compact layout shows more than 3 rows; the normal layout shows fewer than 5.
- M11.5 A tooltip shows `Ctrl/Cmd`, ignores a custom binding, or shows empty parentheses when unbound.
  With Reopen Last unbound, the empty-state tip still names Ctrl/Cmd+R.
- M11.6 The Mini-player menu label is ellipsised at the standard menu width.
- M11.7 The Open URL field is narrower than 400 px in a 1000 px window, or overflows at 480.
- M11.8 Previous moves when the speed label changes; the chip is under 24 px high.
- M11.9 The mini-player exit button is skipped by Tab or ignores Enter.

## P12 `settings-screen`
- M12.1 At 1600 px a settings row is wider than 760 or not centred; at 480 px layout changed.
- M12.2 Clear recent files or Reset all does not send an empty jump list.
- M12.3 Either leaves stored errors on disk.
- M12.4 The General rows are in the old order; a subtitle still says `Ctrl/Cmd` or "this dialog".
  With New window unbound, the multiple-windows subtitle still names Ctrl/Cmd+N.

## P6c gates (appended to `scripts/test-all.failures.md`)
1. A skipped build smoke shows PASS. 2. `outdated` or `cacert` shows PASS. 3. A lint violation does not fail `test:all`. 4. A SKIP or ADVISORY step fails the run.
