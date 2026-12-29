# Manual QA checklist (pre-stable)

## Platform and package E2E failure inventory

Write and run these checks before changing dependency or packaging code. A platform
check fails closed: skipped host tools are reported as skipped, never as proof.

- Dependency resolution can select an incompatible `dbus`, `file_picker`, or
  `tray_manager` API while the lockfile still looks valid.
- Tray initialization can compile but fail at runtime because icon paths,
  listener callbacks, menu constructors, or destroy calls changed.
- Linux MPRIS and idle-inhibit calls can compile but lose D-Bus connection
  lifetime, property types, or command dispatch after a `dbus` upgrade.
- File-picker open, directory, multi-file, and save flows can return changed
  path/URI shapes or platform exceptions.
- A package can contain the app binary but omit native media libraries, runtime
  DLLs, update helper, desktop metadata, licenses, or Flatpak permissions.
- A candidate package can have the wrong version, stale hash, missing signature,
  invalid signature, or an artifact from another platform.
- A stale DEB/RPM or its signature can leak from a previous build into checksums,
  the GitHub draft, or a mirror after those formats are retired.
- The draft verifier can accept a remotely uploaded DEB/RPM or require obsolete
  Linux package proof instead of the current six-artifact matrix.
- Linux install guidance can stop recognizing an older DEB/RPM install, or can
  continue linking to package downloads that are no longer produced.
- A release artifact can use a canonical unversioned filename while a harness
  incorrectly treats the filename as the version source; version proof must
  come from the required release argument plus checksum/manifest metadata.
- A supplied executable can be unrelated to the inspected package, or a
  Flatpak wrapper can lose repeated command arguments, producing a misleading
  launch result.
- Windows MSI can fail to install, launch, open a deterministic fixture, or pass
  Authenticode/Ed25519 verification.
- macOS DMG/ZIP can fail to mount, launch, pass codesign/Gatekeeper checks, or
  open a deterministic fixture.
- Linux AppImage/tar/Flatpak can fail without the pinned library and dependency
  closure, expose an incorrect desktop entry, or lack required D-Bus/media
  permissions.
- Linux CMake can compile against distro libmpv, package a stale build-tree
  library, or resolve a pending/mismatched builder report without failing
  closed. The build receipt, archive hash, runtime selection, and shipped
  source/legal files must all refer to the current `linux-x64` pin.
- A bundled `libmpv.so.2` can fail to load and silently fall back to a different
  host libmpv; if the sibling bundled file exists but fails, startup must show
  the missing-runtime screen instead of accepting a host decoder.
- Flatpak staging can copy `libssl.so.3` or `libcrypto.so.3` over the runtime's
  OpenSSL libraries or lose the libmpv source receipt and notices.
- Smoke tooling can report success after a timeout, missing executable, missing
  fixture, skipped trust command, child process crash, or process-tree leak.
- An app can write a passing receipt and immediately crash, or report a later
  playback error after initial success; both must invalidate package proof.
- A process can remain alive without opening the fixture or entering a playing
  state; process survival is not playback proof. A playback receipt must be
  produced by the env-gated probe inside the candidate app and bound to this
  run/version/fixture. Normal launches never activate the probe.
- An older `desktop-playback.v1` or package-v2 receipt can still claim the old
  FFmpeg floor or a pass bit without proving which native library loaded; old
  schemas must stop certifying any of the six shipped formats.
- A report can name a system `libmpv`, an unresolved SONAME, or a library outside
  the extracted app/provider and still claim successful native checks. The app
  must report the absolute loaded file, its digest, and its exact in-package
  provider path.
- A provider can load an older libmpv or FFmpeg while returning a successful
  initialization. Release proof must require FFmpeg 9.0.2 and mpv
  `mpv v0.42.0` on
  every platform (the macOS `-dirty` suffix is allowed), including both
  universal macOS slices.
- An audio-only fixture or a process-level playing flag can pass without video
  decode/rendering. Proof must capture a valid screenshot of a decoded video
  frame from the candidate player's output.
- A seek request can return while playback remains at the original time, and a
  subtitle command can succeed without selecting or rendering the cue. Proof
  must observe the post-seek time and active fixture subtitle text.
- A screenshot can be stale, empty, corrupt, or unrelated to the candidate's
  video fixture; its fresh PNG bytes and dimensions must be recorded and
  checked against the playback receipt.
- A macOS DMG can remain mounted after an extraction/copy failure if detach is
  not in a finally path; a tarball can write outside staging through traversal
  entries if archive paths are not checked before extraction.
- E2E output can omit command lines, host/version data, fixture hashes, logs, or
  failure exit codes, preventing repeatable release audit.
- Repeated smoke runs can overwrite evidence or mix artifacts from different
  versions/platforms.

The deterministic fixture and platform smoke harness below must emit a JSON
report plus raw command logs under `test-results/e2e/<os>/` or
`test-results/release-proof/<version>/`.

Portable Linux native staging has its own fixture E2E. It verifies the
`linux-x64` resolver target, installed library bytes, dependency closure,
`$ORIGIN` RPATHs, system GTK/OpenSSL exclusions, and retained builder receipt,
headers, and legal notices. The repeatable evidence artifact is
`test-results/e2e/linux-portable-libmpv/portable-linux-libmpv.json` and is
explicitly synthetic; it is not package or release proof.

## Repeatable desktop E2E commands

Generate the deterministic AVI/SRT video fixture and WAV audio fixture per platform runner:

```powershell
node scripts/platform-release-smoke.js fixtures `
  --output test-results/e2e/windows/fixtures `
  --report test-results/e2e/windows/fixture-report.json
```

Run the standalone transport integration E2E on each desktop host. It is a
real-player check, but its historical playback-v1 report is not candidate
package proof. Set `DACX_E2E_REPORT` to a unique OS/version path; do not reuse
another host's report.

```text
DACX_E2E_FIXTURE=<fixture>/release-smoke.wav
DACX_E2E_VERSION=<version>
DACX_E2E_RUN_ID=<unique-run-id>
DACX_E2E_REPORT=test-results/e2e/<os>/desktop-playback.json
fvm flutter test integration_test/platform_release_smoke_test.dart -d <windows|macos|linux>
```

The native libmpv contract integration test opens a deterministic video and
subtitle, verifies the resolved app-local library and exact runtime versions,
then checks the rendered frame, seek, and active cue. Run it with the stable
WAV fixture required by its setup:

```text
DACX_E2E_FIXTURE=<fixture>/release-smoke.wav
fvm flutter test integration_test/libmpv_contract_test.dart -d <windows|macos|linux>
```

`integration_test/window_modes_e2e_test.dart` drives the real window through mini-player and fullscreen, writing `window-modes.json` beside `DACX_E2E_REPORT`.

For **release proof on a real macOS/Linux desktop**, require strict geometry
checks (keep the fixture/version/run/report environment above):

```text
DACX_E2E_HARD_GEOMETRY=1 fvm flutter test integration_test/window_modes_e2e_test.dart -d <macos|linux>
```

This flag makes geometry checks enforcing rather than advisory. Do not enable
it by default for headless CI, and do not substitute advisory headless results
for strict real-desktop release proof. The Linux timeout cause is still unknown;
rerun CI before claiming it fixed. On a timeout, retain the incomplete
`window-modes.json` phase receipt and raw logs to locate the last native-init or
restoration phase reached.

Run package candidate smoke only with an executable extracted or installed
from that exact candidate. `--no-launch` is inspection only and returns exit
code 2. It never produces release proof.

```text
node scripts/platform-release-smoke.js package --platform <win|mac|linux> \
  --artifact <release-artifact> \
  --extract \
  --fixture <fixture>/release-smoke.avi \
  --expected-sha256 <64-hex-digest> \
  --signature <detached-signature> \
  --checksums <sha256sum-file> \
  --proof-metadata <release-proof.json> \
  --version <version> \
  --playback-report <app-writable-receipt>/desktop-playback.json \
  --report test-results/release-proof/<version>/<os>-<format>.json
```

Use `--executable` instead of `--extract` when package installation happens
outside the harness. For Flatpak use the actual `flatpak` launcher plus repeated
`--launch-arg` values targeting the exact candidate ref (see below), not a
generic wrapper or app ID alone. A supplied external executable must be bound by
the proof metadata executable hash; extracted binaries are bound to staging.

Harness report records top-level version/schema, artifact bytes/hash, fixture
hash, child command/output, process-tree cleanup, playback receipt, required
runtime paths, and host trust commands. Windows runs PowerShell Authenticode
validation; macOS runs `codesign` and `spctl`; Linux runs GPG validation when
`--signature` is supplied. Every Linux proof command must supply both
`--signature` and `--checksums`, as well as the expected artifact hash and
proof metadata. Missing host tools, missing trust inputs, or a
process that merely survives the timeout leave report `incomplete`, not
`passed`. Only a fresh desktop-playback-v2 receipt from the candidate app's env-gated
probe can complete playback proof. The package harness launches the candidate
with the AVI/SRT fixtures and writes the frame path into DACX_E2E_FRAME_SCREENSHOT.
The receipt must bind the installed version, run ID, both fixture hashes, exact
FFmpeg 9.0.2/mpv `mpv v0.42.0` versions, and the absolute library path, digest, and
size inside the package. It also needs a valid PNG from the decoded video frame,
a seek observed near one second, and the active fixture subtitle cue. macOS
proof additionally checks both universal slices. Old package-v2 or playback-v1
reports cannot satisfy the current package-v3 gate.

For sandboxed macOS packages and Flatpak, the AVI and SRT fixtures must be
readable, and the playback receipt and frame screenshot paths must be writable
**inside the app sandbox**. Repository-local
paths are not automatically accessible. For example, place the fixture in
Downloads/Music and the receipt in a dedicated Pictures subdirectory (these are
already permitted by the shipped entitlements/manifest). Keep the host harness's
`--report` in `test-results/release-proof/<version>/`; do not relax sandbox
permissions just to get a passing smoke result.

`--extract` prepares MSI administrative installs, macOS DMG/ZIP bundles, and
Linux tarballs into report-local staging. Linux AppImage launches directly on
Linux. Flatpak requires the exact ref and candidate/installed commit binding
below.

Prove all six shipped formats before release: Windows MSI, macOS DMG and ZIP,
and Linux AppImage, Flatpak, and tar.gz. Use the generic command separately for
macOS DMG and ZIP; do not reuse a DMG proof for ZIP bytes. The draft verifier
requires each format and ignores playback receipts, not missing package proof.

Prove each Linux artifact on a Linux host before release. Generate fixtures
first and supply a fresh candidate-app receipt on each run:

```text
node scripts/platform-release-smoke.js package --platform linux \
  --artifact release/Dacx-Linux-x86_64.AppImage \
  --fixture <fixture>/release-smoke.avi \
  --expected-sha256 <64-hex-digest> \
  --signature release/Dacx-Linux-x86_64.AppImage.asc \
  --checksums release/SHA256SUMS-Linux-x86_64.txt \
  --proof-metadata <release-proof.json> \
  --version <version> \
  --playback-report test-results/release-proof/<version>/appimage-playback.json \
  --report test-results/release-proof/<version>/linux-appimage.json
node scripts/platform-release-smoke.js package --platform linux \
  --artifact release/Dacx-Linux-x86_64.flatpak \
  --launcher flatpak --launch-arg run --launch-arg <candidate-full-ref> \
  --fixture <sandbox-readable-fixture>/release-smoke.avi \
  --expected-sha256 <64-hex-digest> \
  --signature release/Dacx-Linux-x86_64.flatpak.asc \
  --checksums release/SHA256SUMS-Linux-x86_64.txt \
  --proof-metadata <release-proof.json> \
  --version <version> \
  --playback-report <sandbox-writable-receipt>/flatpak-playback.json \
  --report test-results/release-proof/<version>/linux-flatpak.json
node scripts/platform-release-smoke.js package --platform linux \
  --artifact release/Dacx-Linux-x86_64.tar.gz \
  --extract \
  --fixture <fixture>/release-smoke.avi \
  --expected-sha256 <64-hex-digest> \
  --signature release/Dacx-Linux-x86_64.tar.gz.asc \
  --checksums release/SHA256SUMS-Linux-x86_64.txt \
  --proof-metadata <release-proof.json> \
  --version <version> \
  --playback-report test-results/release-proof/<version>/tar-playback.json \
  --report test-results/release-proof/<version>/linux-tar.json
```

For Flatpak, install the exact candidate bundle first and ensure both `flatpak`
and `ostree` are available. Inspect the bundle in a **fresh isolated OSTree
repository**, not the user/system Flatpak installation:

```text
ostree --repo=<isolated-inspection-repo> init --mode=archive
flatpak build-import-bundle <isolated-inspection-repo> release/Dacx-Linux-x86_64.flatpak
ostree --repo=<isolated-inspection-repo> refs
ostree --repo=<isolated-inspection-repo> rev-parse <candidate-full-ref>
```

Use the single imported ref (for example `app/run.rosie.dacx/x86_64/stable`) as
`<candidate-full-ref>`. Record its app ID and 64-hex commit alongside the bundle
SHA-256 in `--proof-metadata`:

```json
{
  "version": "<version>",
  "artifacts": {
    "Dacx-Linux-x86_64.flatpak": {
      "sha256": "<64-hex-bundle-sha256>",
      "flatpakAppId": "run.rosie.dacx",
      "flatpakCommit": "<64-hex-candidate-commit>"
    }
  }
}
```

The harness repeats this isolated import automatically, checks the single
candidate ref and commit, compares the installed commit with
`flatpak info --show-commit <candidate-full-ref>`, and launches that same ref.
Its temporary inspection repository is cleaned afterward. An app ID alone,
wrapper executable hash, stale installed commit, or architecture/branch/command
override cannot provide this proof.

Current dependency boundary: `dbus` remains on 0.7.15 because `desktop_drop`
0.8.4 requires `dbus ^0.7.10`. Upgrade `dbus` only after a compatible
`desktop_drop` release exists; do not force an override in release builds.

Run on **Windows (MSI or debug)**, **macOS 15+**, and **Linux**: prefer **AppImage** (ideally via [AppManager](https://github.com/kem-a/AppManager)); include Flatpak or tar when available. Use a short local audio file, a video file, and an `.m3u` / `.pls` with 2+ entries.

Tick items as you go before a stable cut. Fix failures as they surface rather than stacking features.

## Playback

- [ ] Open File / Open Folder / Open Playlist from UI (and macOS File menu where applicable)
- [ ] Empty state: ⋯ more menu **Open URL** works **without** media; `Ctrl/Cmd+U` opens URL dialog
- [ ] Drag-and-drop a supported file onto the empty state
- [ ] Play / pause / stop / seek / mute / volume
- [ ] Cycle playback speed from transport chip and `[` / `]` / `\`; OS Now Playing / SMTC / MPRIS reflects rate
- [ ] Loop modes; queue prev/next wraps or stops as expected (tooltips: Shift+P / Shift+N)
- [ ] Reopen Last restores the previous file (Ctrl/Cmd+R)
- [ ] With **Resume from last position** on: seek into a file, quit or stop, reopen the same file (or Reopen Last) and land near the saved position
- [ ] With resume on: seek near the end, reopen; resume should clear / start near the beginning (no stuck near-end seek)
- [ ] Load external audio / subtitle from the more menu when media is open
- [ ] Sleep timer (⋯ menu): set 15/30/45/60 → playback stops when it fires; Off cancels

## Queue / playlists

- [ ] Multiple files enqueue; drag-reorder works (handle visible; screen reader mentions reorder)
- [ ] Shuffle toggle on drawer **and** more menu (OS shuffle stays in sync); quit/relaunch keeps preference
- [ ] Clear queue
- [ ] Save Playlist exports `.m3u`; re-open that playlist and a `.pls`
- [ ] Quit and relaunch shows empty home (no auto-loaded queue/media)
- [ ] With **Auto-play on file open** off: an opened file waits for Play; after Play, the queue goes on by itself to the next item

## OS chrome

- [ ] Media session / Now Playing / SMTC / MPRIS shows title + artwork and responds to play/pause
- [ ] Media-session artwork: play a file with embedded cover art; OS chrome shows art (not blank/stale from a prior track)
- [ ] Display does not sleep while video plays (idle inhibit); leave playing ≥1-2 min
- [ ] Windows: Jump List recents + taskbar progress while playing
- [ ] macOS: File menu + Dock menu New Window / Open; Open Recent → Clear Menu
- [ ] Linux AppImage: Check for Updates mentions AppManager and/or replacing the AppImage; a legacy DEB/RPM install is identified and shown migration guidance
- [ ] Linux AppImage/tar/Flatpak play a local file **without** installing distro libmpv.
- [ ] Linux bundle has `lib/libmpv.so.2` and matching `share/doc/dacx/libmpv/source-receipt.json`; source report, headers, and legal notices remain beside it.
- [ ] Startup uses the sibling bundled library by absolute path; an existing but unloadable bundled file does not fall back to host SONAMEs.
- [ ] Linux bundles leave `libssl.so.3` and `libcrypto.so.3` to the host/Freedesktop runtime.
- [ ] Windows: second launch with no file restores the existing window (does not spawn a second instance). Open With / file argument while tray-hidden also restores and focuses.
- [ ] macOS: Dock click restores a tray-hidden window
- [ ] Fullscreen: chrome + cursor auto-hide; mouse/key reveals; click pauses; scroll changes volume
- [ ] Clear queue asks for confirmation; confirming stops playback if something is playing
- [ ] Linux MPRIS: lock-screen scrubber does not jitter from Seeked spam while playing
- [ ] Minimize to tray (Appearance, off by default): close hides; tray icon is visible on Windows and macOS; tray Show restores; tray Quit exits

## Settings / updates

- [ ] Escape from Settings returns to the player (same as back)
- [ ] Escape closes the play queue drawer; a second Escape exits fullscreen when active (including OS/title-bar fullscreen)
- [ ] Keybind capture: Escape cancels without saving a binding
- [ ] Opening an unrecognized extension warns with a snackbar (playback may still be attempted)
- [ ] Failed external audio/subtitle load shows a snackbar
- [ ] Flatpak (if tested): dropping inaccessible files mentions sandbox / inaccessible paths
- [ ] Appearance: theme, accent; Win/mac blur + opacity without Experimental master switch
- [ ] Turning **Experimental off** on Win/mac does **not** clear Appearance blur / opacity
- [ ] Hardware decode change applies without requiring app restart (copy matches behavior)
- [ ] Settings → Keyboard shortcuts opens the full editable F1 keybinds dialog
- [ ] Experimental section: Linux compositor blur appears when master is on (WIP lane; expected unstable). Multi-audio mix must **not** appear.
- [ ] Seek thumbnails toggle lives under Playback settings (not the more menu)
- [ ] Check for Updates opens a sensible path (self-update on Win MSI / macOS Applications; Linux install-type guidance, including migration guidance for legacy DEB/RPM installs)
- [ ] Windows MSI self-update burn-in: `dacx-update-helper.exe` next to `dacx.exe`; after Apply, no `.ps1` under `%LOCALAPPDATA%\Dacx\updates`; `helper.log` shows wait → sha256 → msiexec → `relaunched …\dacx.exe`; app returns like macOS update & restart
- [ ] Windows recovery boundary: `v0.11.0` / `v0.11.1-beta.1` requires one manual `v0.11.1` MSI install; test a later in-app update from `v0.11.1`
- [ ] Force a self-update failure: dialog retains the diagnostic error and **Download the update manually** opens the Rosie update page for stable builds or the exact GitHub prerelease page for beta builds
- [ ] Flatpak (if tested): empty-state copy mentions picker; update guidance mentions reinstalling the `.flatpak` (not Flathub / `flatpak update`)

## 1.1.0 changes

- [ ] Fullscreen: video does not resize when controls show or hide; controls stay up while hovering the dock, dragging seek or volume, with the ⋯ menu or queue open, and while paused; otherwise controls and cursor hide after 3 s
- [ ] Mini-player with audio: no title bar; cover art fills the window; hover shows title, artist, prev / play-pause / next and seek; overlay fades after 2 s idle; dragging moves the window; double-click leaves
- [ ] Mini-player with video: window keeps the video aspect ratio while resizing; leaving restores the previous size and the 480×320 minimum
- [ ] Mini-player: toggle twice quickly; leaving restores the original size and always-on-top setting
- [ ] Linux: mini-player keeps the GTK header bar and can be moved by it
- [ ] Window geometry: quit while normal, maximized, and in mini-player; relaunch restores the last normal size, and maximized reopens maximized
- [ ] Windows + blur: switch focus while maximized and fullscreen; window does not jump or resize
- [ ] Scroll volume with a notched mouse wheel (one step per notch) and a trackpad (no jump to 0 / 100)
- [ ] Single click on video pauses after the double-click detection window; double-click toggles fullscreen without treating the first click as a pause
- [ ] Queue drawer **Add files**: audio files are visible and selectable on Windows and Linux; picker opens in the last folder
- [ ] Network paths: open a file from `\\server\share` by Open File and by drag-and-drop; it plays. The same path passed on the command line is refused
- [ ] ⋯ menu opens next to its button; sleep timer and Tracks submenus work with mouse and keyboard; shortcut hints match custom keybinds
- [ ] macOS: `Cmd+,` opens Settings once (native menu and shortcut do not double-open)
- [ ] New shortcuts: `Q`, `Shift+S`, `Ctrl/Cmd+,`, `I`, `Shift+Left/Right` (holds repeat)
- [ ] Click the duration label: switches to `-mm:ss` remaining; relaunch keeps the choice
- [ ] Tray (minimize to tray on): Play/Pause, Next, Previous enable correctly; tooltip shows the title; Windows left-click restores the window, right-click opens the menu
- [ ] Beta channel update: What's new dialog shows the release's changes; Release notes opens GitHub; Windows: Cancel during download closes quietly and leaves no partial MSI under `%LOCALAPPDATA%\Dacx\updates`
- [ ] System media overlay (Windows and macOS): play a tagged track, then an untagged one; artist and album clear
- [ ] Empty state at 480×320: no overflow; looks the same before and after opening files, with no file names on it
- [ ] History button in the dock: disabled on a fresh profile; after opening a file its menu lists Reopen last file, the recent files and Clear recent files. Windows: Clear also empties the Jump List
- [ ] Audio view in a 480×320 window and the mini-player: no overflow; album name shown when tagged
- [ ] Playlist titles: open an `.m3u` with `#EXTINF` lines and a `.pls` with `TitleN` entries; the play queue shows those titles. Save the queue as a playlist, reopen it, and the titles are still there
- [ ] Windows taskbar paused state: play a file, pause; the taskbar progress bar stays visible at the current position in the paused (yellow) state. Stop, or let the file end, and the bar clears
- [ ] Windows media overlay: play a video file; the overlay shows it as video, not music
- [ ] Mini-player then fullscreen: in the mini-player, press `F`; Dacx goes to fullscreen with the normal layout. Press Escape; the window returns to windowed at the size it had before the mini-player
- [ ] Mini-player and Always on top: in the mini-player, change Always on top in Settings; the window stays pinned on top
- [ ] Fullscreen Tab: in fullscreen, press Tab; the hidden controls appear and can be reached with the keyboard
- [ ] Settings while a dialog is open: open Media Info, then press `Ctrl/Cmd+,`; Settings opens over the dialog

## 1.1.0 Audit 10 checks

- [ ] Open a text file renamed to `.mp3`: Dacx shows a message, and the player does not stay shown as loaded with nothing playing
- [ ] Queue three files, delete the middle one from disk, then press Next: Dacx skips it and shows one message
- [ ] Launch Dacx from a terminal with several files, including one named `Show: Ep 1.mp3` (macOS or Linux): every file opens, the first plays and the rest are queued in order
- [ ] Open File: select several files; the first plays and the rest are queued. Select a playlist with other files; the playlist is skipped
- [ ] Open an http stream and watch for the buffering spinner over the video; it clears once playback resumes and does not appear for a local file
- [ ] Tab through the queue drawer: each row shows a visible focus outline when it has keyboard focus
- [ ] Window title: while a file plays, the taskbar (Windows), Mission Control (macOS) and the Linux title bar show the media title; after Stop they show `Dacx`
- [ ] Hover the seek bar on a file with chapters: chapter ticks are visible, and the hover label names the chapter under the pointer
- [ ] Open Media info on an audio file and on a video file: the audio file shows no video rows, and the video file shows its video codec and frame rate

## 1.1.1 changes

- [ ] Windows: close Dacx with the title-bar button, once idle and once while a video plays; the window disappears at once, and Event Viewer shows no new error (event ID 1000) for `dacx.exe`
- [ ] Windows: open a file from Explorer right after closing Dacx; the file opens in a new window
- [ ] Windows, with an older Dacx installed: run `msiexec /i Dacx-Windows-x64.msi /qb` and press Cancel while files are copied; the old version still starts, and Installed apps lists Dacx once
- [ ] Subtitles: a text track and an image track (PGS) appear; font size, vertical position, outline size and colors in Advanced playback change the text; a saved screenshot contains no subtitles
- [ ] Pause and resume a few times; the system media controls follow every time
- [ ] Seek bar: hover near the start, the middle and the end, then click; playback continues at the time that was shown
- [ ] Let a file with several audio tracks play to its end, then replay it; the ⋯ menu still lists the tracks

## Trust smoke

- [ ] Unsupported / unsafe paths (e.g. credential URLs) are refused with feedback
- [ ] Screenshot save works when media is playing
- [ ] Media Info shows title / artist / album when tags are present
- [ ] macOS: updated app remains Developer ID signed / Gatekeeper-happy after self-update
- [ ] Windows release build: MSI passes Ed25519 manifest, SHA-256, and configured Artifact Signing publisher checks
