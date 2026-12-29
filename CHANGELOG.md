> [!NOTE]
> 🅱️ This is a Beta build.

# ⬇️ Downloads

| <img height="20" src="https://raw.githubusercontent.com/BurntToasters/bcls/main/media/windows.png" /> Windows | <img height="20" src="https://raw.githubusercontent.com/BurntToasters/bcls/main/media/mac.png" /> macOS | <img height="20" src="https://raw.githubusercontent.com/BurntToasters/bcls/main/media/linux.png" /> Linux |
| :--- | :--- | :--- |
| **MSI:** [x64](https://github.com/BurntToasters/Dacx/releases/download/v1.1.1-beta.3/Dacx-Windows-x64.msi) | **[Universal DMG](https://github.com/BurntToasters/Dacx/releases/download/v1.1.1-beta.3/Dacx-macOS.dmg)** | **AppImage:** [x64](https://github.com/BurntToasters/Dacx/releases/download/v1.1.1-beta.3/Dacx-Linux-x86_64.AppImage) |
| | **[Universal ZIP](https://github.com/BurntToasters/Dacx/releases/download/v1.1.1-beta.3/Dacx-macOS.zip)** | |
| | | **Flatpak:** [x64](https://github.com/BurntToasters/Dacx/releases/download/v1.1.1-beta.3/Dacx-Linux-x86_64.flatpak) |
| | | **TAR (Generic Linux):** [x64](https://github.com/BurntToasters/Dacx/releases/download/v1.1.1-beta.3/Dacx-Linux-x86_64.tar.gz) |

> [!IMPORTANT]
> The `.asc` files are my normal GPG signatures which you can verify using my GPG Public Key: https://tuxedo.rosie.run/GPG/BurntToasters_0xF2FBC20F_public.asc.
>
> ⚠️ Arm64 Linux and Windows Binaries are NOT available at the moment. Its something I may get around to in the future but its not a priority.

### ℹ️ Enjoying Dacx? Consider [❤️ Supporting Me! ❤️](https://rosie.run/support)

## Changes in `v1.1.1-beta.3:`
- **Fix - Sleep timer:** When the computer sleeps past the end of the timer, playback now stops after it wakes up. Before, the timer showed zero and playback went on.
- **Fix - Track menus:** The audio and subtitle track menus now mark the track that is playing. After you turn subtitles off, `V` no longer needs two presses when the next file shows subtitles again.
- **Fix - Recent files:** Choosing the file that is already loaded now continues it when it is paused, and plays it from the start when it has ended. Before, nothing happened when auto-play was on.
- **Fix - Playlists:** `.m3u8` files that are only a list of files now open as a playlist. Playlists saved by older Windows programs now find files with curly quotes or dashes in their names.
- **Fix - Folders:** Opening a folder no longer adds macOS `._` files or files from the trash to the queue. Folders now also open from the command line and Open With. Messages for empty, missing or very large folders are clearer.
- **Fix - Queue:** Toggling shuffle while a folder or playlist is still opening no longer discards the new queue.
- **Fix - Keyboard focus:** After you switch to another app and back, an open dialog or Settings keeps the keyboard. Before, keys such as `M` and `F` controlled the player behind it. Pressing a shortcut twice no longer opens the same dialog twice.
- **Fix - Hidden window:** While the window is hidden, the tray menu, the window title and the system media controls stay up to date, and volume, loop, speed and shuffle commands work at once.
- **Fix - Small windows and large text:** The update dialogs and Settings now fit. `Escape` closes the licences page.
- **Fix - Equalizer:** The band labels now show half steps. Before, 0.5 dB and 1 dB looked the same.
- **Fix - Update check:** The update check no longer fails on slow PCs where Windows needs a long time to load its certificates.
- **Fix - macOS menu bar:** Dacx stays in the menu bar when you close its window with "Minimize to system tray" on. A file opened from Finder brings the window back, and hiding a fullscreen window no longer leaves a black space.
- **Fix - Windows with several windows:** A file that you open now always goes to the main window. Dacx also starts normally when only a secondary window is still open.
- **Fix - Windows media controls:** Album art now appears in the Windows media overlay.
- **Fix - Linux media controls:** Desktop widgets now follow seeks, and their buttons are disabled while nothing is loaded.
- **Update - Licences:** The licences page now lists mpv and FFmpeg.
- **Testing:** A new long-session test opens hundreds of files with the real playback engine and checks memory, open files and threads. The macOS menu bar and the Windows file handoff are now tested on every change.

## Changes in `v1.1.1-beta.2:`
- **Security - Media files:** A crafted media file, playlist or subtitle file can no longer make Dacx connect to a network share or read unrelated files on your computer. Because of this, cue sheets, mpv EDL files and local HLS playlists that mix local files with web addresses no longer play.
- **Security - Logs:** Exported debug logs now hide file paths and web addresses in more cases.
- **Update - Auto-play:** With "Auto-play on file open" off, a playing queue now continues to the next item. The setting only affects files that you open yourself.
- **Fix - Seek preview:** Dacx no longer crashes on Macs without accelerated graphics, such as virtual machines, when the seek preview starts. The preview also follows the hardware decoding setting now.
- **Fix - Damaged settings:** On Windows and Linux, a damaged settings file no longer stops Dacx from starting. Dacx keeps a copy of the damaged file.
- **Fix - Resume:** Files that open slowly, for example from a sleeping disk, now resume at the saved position. With two windows open, a file resumes where the other window left it, and one window no longer deletes a position the other just saved.
- **Fix - Seek bar:** The bar moves smoothly instead of once per second. It no longer freezes when it disappears during a drag.
- **Fix - Seeking with the keyboard:** When you hold an arrow key, every step now counts.
- **Fix - Fullscreen:** The title bar buttons and a double-click on the title now leave fullscreen. On macOS, `Escape` also works while the window still animates into fullscreen.
- **Fix - Mini-player:** A maximized window gets its normal size back after the mini-player.
- **Fix - Track shortcuts:** `V`, `A` and `J` now continue from the track that is playing. In a file without subtitles, `V` shows "Subtitles: Off".
- **Fix - Queue:** Removing items after Stop no longer starts playback. "Remove missing" keeps your place when a file is in the queue twice.
- **Fix - System media controls:** Controls that you turn on in the middle of a track now show its title, length and state.
- **Fix - Shortcuts:** Resetting a shortcut now asks first when another action uses that key.
- **Fix - Menus:** Menus are no longer see-through when window blur is on.
- **Fix - Windows Jump List:** "Clear recent files" now also clears the file names in the taskbar menu.
- **Fix - Windows updates:** The downloaded installer (about 65 MB) is removed after an update.
- **Fix - Linux tray:** When the desktop shows no tray icon, closing to the tray now minimizes the window instead of hiding it.
- **Testing:** The real playback engine tests now also cover crafted media files and the seek preview. A new desktop test covers the Linux tray.
- **PKG:** Updated dependencies.

## Changes in `v1.1.1-beta.1:`
- **Update - Subtitles:** The video engine now draws subtitles. The text has an outline, sits inside the picture and grows with the video. Before, it was small text on a translucent box at the bottom of the window. Low-resolution videos show softer text. Saved screenshots still contain no subtitles.
- **Fix - Subtitle settings:** Font size, vertical position, outline size and colors now take effect. Before, they did nothing.
- **Fix - Image subtitles:** Image subtitles, such as PGS tracks from Blu-ray files, now appear.
- **Fix - Slow close:** On Windows and Linux, the window now disappears as soon as you close Dacx. Dacx then saves its state and ends directly, instead of shutting down the engine piece by piece. This targets the 1 to 2 second freeze when closing on Windows.
- **Fix - Opening a file while closing:** On Windows, a file that you open while Dacx is closing now opens in a new window instead of getting lost.
- **Fix - Failed Windows update:** When an update cannot be installed, Windows now puts the previous version back. If no version is left, a message shows where to download Dacx.
- **Fix - System media controls:** The controls in Windows, macOS and Linux now change to paused as soon as you pause. Before, they often kept showing that Dacx was playing.
- **Fix - Seek bar:** The time and the preview picture shown on hover now match the place a click seeks to. Chapter ticks, bookmarks and the A-B range are drawn at their exact positions.
- **Fix - Replay:** Audio tracks, subtitle tracks and album art stay available after a file ends and you play it again.
- **Fix - Saved positions:** A short read error no longer erases the saved playback positions.
- **Fix - Recent files:** Recent files on a network share that does not answer no longer delay closing Dacx.
- **Fix - Adding many files:** Adding hundreds of files at once is much faster on macOS.
- **Codebase:** Removed about 1,600 lines of unused code, including the build scripts for the retired DEB and RPM packages.
- **Testing:** Audit 13 adds documented failure modes and E2E tests for the fixes above, each writing a JSON report under `test-results/e2e/<os>/`. Subtitles and track lists are tested with the real playback engine on Windows, macOS and Linux.
- **Flutter:** Updated FVM to `3.50.4`.
- **PKG:** Updated dependencies. Dart package updates now skip versions that were published less than 72 hours ago.

## Changes in `v1.1.0:`
### IMPORTANT: This release contains breaking changes - DEB and RPM packages are now fully retired and no-longer offered.
- **NEW - Fullscreen controls:** In fullscreen, the title bar and controls now slide in over the video, so the video no longer resizes. They stay visible while you hover or drag on them, while a menu or the queue is open, and while playback is paused. Otherwise they hide after 3 seconds, and the cursor hides with them. Press Tab to show them; hidden controls cannot be reached with the keyboard.
- **NEW - Mini-player:** The mini-player has its own compact layout with no title bar. Drag anywhere to move the window. Hover to show the title, previous / play-pause / next, and a seek bar. Audio shows its cover art, and video windows keep the video's aspect ratio. Double-click to leave the mini-player. Pressing F or choosing Fullscreen leaves the mini-player first, and changing Always on top in Settings no longer unpins it.
- **NEW - More menu:** The ⋯ menu opens instantly next to its button. Sleep timer and track options are in submenus, and items show their keyboard shortcuts.
- **NEW - Shortcuts:** `Q` toggles the play queue, `Shift+S` stops, `Ctrl/Cmd+,` opens Settings, `I` shows media info, and `Shift+Left/Right` seeks 30 seconds. You can rebind all of them. Settings also opens while a dialog is showing.
- **NEW - Remaining time:** Click the duration next to the seek bar to switch between total and remaining time. The choice is remembered.
- **NEW - Tray controls:** The tray menu now has Play/Pause, Next and Previous. The tray tooltip shows what is playing. On Windows, left-clicking the tray icon restores the window.
- **NEW - Updates:** Before an update installs, Dacx shows what's new in that release and links to the full release notes. You can cancel a Windows update download.
- **NEW - Network paths:** Files on network shares (`\\server\share`) now open when you pick them in a dialog, drop them, or reopen them from the history menu or the queue. Network paths from the command line, Open With, playlist files and media controls are still refused.
- **NEW - Formats:** Folder scans, drops and pickers now accept `m4b`, `oga`, `mka`, `ac3`, `eac3`, `dts`, `amr`, `weba`, `3gp` and `f4v` files.
- **NEW - Playlist titles:** The play queue shows the titles stored in `.m3u` (`#EXTINF`) and `.pls` (`TitleN`) playlists. Saving the queue as a playlist keeps them.
- **NEW - Windows taskbar:** The taskbar progress bar stays visible while paused and shows the paused state. It clears when playback stops or ends.
- **NEW - Open File with several files:** Open File accepts several files at once. The first file plays and the rest are added to the queue. Playlist files in a multi-selection are skipped.
- **NEW - Buffering indicator:** Streams that buffer for more than 0.4 seconds show a spinner over the video.
- **NEW - Chapters on the seek bar:** Chapters appear as ticks on the seek bar, and hovering the bar shows the name of the chapter under the pointer.
- **Update - Empty state:** Open File is now the main action.
- **Update - History menu:** Reopen Last and recent files now live in the dock's history menu. Clearing recent files also clears the stored error log and the Windows Jump List.
- **Update - Audio view:** The now-playing view adapts to small windows and the mini-player instead of overflowing. It shows the album name when the file has one.
- **Update - Transport:** Previous and Next are disabled when there is nothing to go to. The volume icon shows muted, low and high levels.
- **Update - Settings:** Wide controls move under their label in narrow windows. You can reach and select accent colors with the keyboard.
- **Update - Playback speed:** The speed chip and on-screen message show the exact rate instead of the nearest preset.
- **Update - Messages:** A new message now replaces the one on screen instead of waiting in a queue. Loading a folder or playlist with missing files shows one summary instead of one message per file.
- **Update - Windows media controls:** Video files show as video, not music, in the Windows media overlay.
- **Update - Window title:** The window title and the title bar show the playing media, and return to `Dacx` when playback stops.
- **Update - Media info:** Media Info shows the video and audio codec, bitrate, sample rate, channels, frame rate and file size. Video rows are hidden for audio files.
- **Update - Keyboard focus:** Queue rows show a visible outline when they have keyboard focus.
- **Update - Equalizer labels:** Each equalizer slider tells screen readers which band it controls and its gain.
- **Update - Queue drawer:** The queue drawer shows the item count, and it scrolls to the current item when it opens on a long queue.
- **Update - Video icons:** Video files show a film icon in the queue and in the history menu.
- **Fix - Add files to queue:** The picker now shows audio files on Windows and Linux, opens in your last folder, and reports errors.
- **Fix - Track title:** The audio view and Media Info show the title and artist even when system media controls are turned off. They no longer keep the previous file's title.
- **Fix - System media controls:** Windows and macOS media overlays no longer keep the previous track's artist or album when the new track has none.
- **Fix - Window size:** Dacx no longer saves the window size while maximized, fullscreen, minimized or in the mini-player. A maximized window reopens maximized, and an invalid saved size falls back to the default.
- **Fix - Mini-player toggle:** Toggling the mini-player twice quickly no longer loses the previous window size. If the resize fails, Dacx stays in the normal layout. Always-on-top returns to your current setting.
- **Fix - macOS install location:** The warning shown when Dacx runs outside `/Applications` now appears instead of failing silently.
- **Fix - macOS screenshot folder:** A custom screenshot folder keeps its access permission after you open files or clear recent files.
- **Fix - Scroll volume:** Trackpads and high-resolution mouse wheels now change volume by one step per notch instead of jumping to 0 or 100.
- **Update - Click to pause:** A single click pauses or resumes after the double-click recognition interval; a double-click toggles fullscreen without toggling playback.
- **Fix - Windows blur:** Focusing the window no longer re-applies blur and nudges the window size when blur is off, maximized or fullscreen.
- **Fix - Performance:** Volume, equalizer, subtitle and appearance sliders and window moves now save settings after you stop changing them, instead of rewriting the settings file on every step. Playback position updates no longer rebuild the controls on every tick, and changing a setting no longer rebuilds the whole app.
- **Fix - Dialogs:** Advanced playback and Media Info dialogs now fit small windows.
- **Fix - Unplayable files:** Files and streams that libmpv cannot play now show a message instead of looking loaded. In a queue, Dacx moves on to the next item, and it stops after one full lap if every item fails.
- **Fix - Queue skip:** Next and Previous skip queue items that cannot be opened, and show one summary message for all of them.
- **Fix - Command line files:** Every file passed on the command line or through Open With now opens. The first file plays and the rest are queued in order.
- **Fix - File names with colons:** File names that contain a colon, such as `Show: Ep 1.mp3`, now open on macOS and Linux.
- **Fix - More menu tracks:** The More menu shows Audio track and Subtitle track only when the file has real choices.
- **Fix - Seek bar jitter:** The time labels use tabular figures, so the seek bar no longer shifts as the time changes.
- **Fix - Reset all settings:** Reset all settings no longer runs the old settings migrations again on the next launch.
- **Fix - Shortcut reassignment:** Reassigning a shortcut now removes it from the old action even when the two differ only in modifier order, or in Cmd versus Ctrl.
- **Codebase:** The player screen is split from one 5,400-line file into focused controllers and widgets. Light and dark themes share one builder, and unused code is removed.
- **Testing:** Audit 9 adds documented failure modes and E2E tests for the player changes above, each writing a JSON report under `test-results/e2e/<os>/`. A real-window test now drives the mini-player and fullscreen on Windows, macOS and Linux and writes `window-modes.json`.
- **Flutter:** Updated FVM to `3.50.2`.
- **Linux packaging:** DEB and RPM artifacts are retired. The candidate release set is Windows MSI, macOS DMG/ZIP, and Linux AppImage/Flatpak/TAR.GZ; existing DEB/RPM installations remain recognized and receive migration guidance.
- **Linux playback runtime:** AppImage, Flatpak, tarball, and Linux builds now use the verified `linux-x64` libmpv builder release instead of the build host's copy. Bundled source receipts, headers, and legal notices travel with the runtime.

## Changes in `v1.0.2:`
- **PKG:** Updated Dependency & Packages.

## Changes in `v1.0.1:`
- **Flutter:** Updated Flutter to `3.47.9`.
- **PKG:** Dependency & Package updates.
- **CA CERT:** Updated CA Cert.

## Changes in `v1.0.0:`
- **NEW - Opt-in advanced playback tools:** Per-file audio/subtitle sync, A-B repeat, playback markers, and subtitle appearance controls are available behind a disabled-by-default setting, preserving Dacx's minimalist default experience.
- **Fix - Resume after quit:** Closing the window, quitting from the tray, or pressing `Cmd+Q` now saves the current position before exit. Pausing also saves it, so pause → seek → quit resumes at the seek target instead of an older position.
- **Fix - Window size and position on quit:** A resize or move made just before quitting is now saved.
- **Fix - macOS Recents:** Deleted or moved files no longer stay in Recents because a saved file-access bookmark exists. Dacx now resolves the bookmark and checks the file is really there.
- **Fix - Playlist import encodings:** `.m3u` / `.pls` files in Latin-1 / Windows-1252 or UTF-16 now import instead of failing. A UTF-8 byte-order mark no longer ends up in the first entry.
- **Fix - Stalled update downloads:** An update download that stops receiving data now fails after 60 seconds instead of hanging the progress dialog. Partial downloads are deleted.
- **Fix - Windows update cancelled:** If the UAC prompt is cancelled or the installer fails, Dacx now reopens the installed version instead of staying closed.
- **Fix - Log privacy:** Copied debug logs now fully redact paths that contain spaces (such as `C:\Users\Jane Doe\…`), quoted paths, and local paths in stack traces. URLs with embedded credentials are stripped instead of shown raw.
- **Fix - macOS startup:** The hardware-acceleration check no longer runs a second time on the UI thread before the first frame.
- **Fix - Linux media artwork:** Artwork for system media controls is now stored in your cache folder (`~/.cache/dacx`) instead of a shared `/tmp` folder, and multiple windows no longer overwrite each other's artwork.
- **Fix - Responsiveness on slow drives:** Opening, dropping, and checking Recents no longer freeze the window while a slow or disconnected network drive is checked.
- **Fix - Hardware decoding setting:** Changing hardware decoding at runtime now updates mpv's `hwdec` property instead of recreating the video controller, which media_kit cannot do mid-playback.
- **Fix - Relative file paths:** Relative paths passed on the command line or forwarded from a second Dacx instance (including Windows Open With) now resolve against the launching process's working directory.
- **Fix - Marker rename dialog:** The rename text field is no longer disposed while the dialog's exit animation is still running.
- **Fix - Window visuals:** Blur, opacity, theme, and minimize-to-tray are reapplied only when those settings actually change, instead of on every settings update.
- **Fix - macOS custom shortcuts:** Custom keybinds recorded with `Cmd` now trigger their action. Before, they never matched, and the action's default shortcut also stopped working.
- **Fix - Open With batches:** If opening a batch of files forwarded from another Dacx instance fails, the error is now logged instead of escaping as an unhandled error. Later Open With requests still open.
- **Fix - Linux media controls shutdown:** Closing Dacx while the MPRIS name probe is running no longer initializes the media session after shutdown.
- **Update - Error log:** Errors are now kept in `errors.log` in Dacx's app data folder (redacted, capped at 512 KB) so they survive a crash or quit. Copying the debug log includes errors from earlier sessions; **Clear** deletes the file.
- **Update - Windows update hardening:** The update helper keeps the verified installer locked until installation finishes, so it cannot be swapped after verification. Opening files from a second Dacx instance can no longer be blocked by a stalled sender.
- **Update - Naming:** Linux media controls now show "Dacx". New screenshots go to `Pictures/Dacx`; an existing `Pictures/DACX` folder keeps being used.
- **PKG:** The unused JNI bridge (`libdartjni`) is no longer built or bundled on Windows and Linux; packaging now fails if it appears.
- **Release safety:** `npm run u` now synchronizes versioned download URLs and creates the next blank changelog section. Release notes, artifact names, checksums, Ed25519/GPG signatures, remote bytes, and platform playback receipts are verified before publication. `test-all` now reads Flutter's final summary and explicit failure markers, handling CRLF output and stale progress counts.
- **Platform E2E:** Windows, macOS, and Linux runners generate deterministic media fixtures and retain repeatable JSON evidence. Packaged smoke requires real duration/playing proof from the exact versioned candidate; process survival alone cannot pass. The macOS packaged smoke test setup is fixed.
- **Dependencies:** Updated Flutter/Dart package baselines, `file_picker`, and `tray_manager` 0.8.0; added `nativeapi_flutter`; kept `dbus` on the newest 0.7 release because `anni_mpris_service` (MPRIS) does not yet support 0.8; refreshed bundled CA certificates (`cacert.pem`).
- **Flutter:** Updated flutter to `3.47.7`.

## ℹ️ Release Info

- **GPG Signed:** My public key is attached to every release to ensure authenticity.
- **GPG Key:** Public key: https://tuxedo.rosie.run/GPG/BurntToasters_0xF2FBC20F_public.asc .
- **Code Signing:** macOS releases are fully signed and notarized. Windows MSIs are fully signed using Azure Artifact Signing. Linux packages are signed with my GPG signature.
- **Windows package:** Dacx ships MSI (not EXE) on Windows, including betas; that is intentional for the self-updater.
- **More info:** See the [README](https://github.com/BurntToasters/Dacx/blob/main/README.md), [FAQ](https://help.rosie.run/dacx/en-us/faq), and [BCLS](https://github.com/BurntToasters/BCLS).
