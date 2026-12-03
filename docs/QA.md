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
- Linux AppImage/Flatpak can fail to launch without host `libmpv`, expose an
  incorrect desktop entry, or lack required D-Bus/media permissions.
- Smoke tooling can report success after a timeout, missing executable, missing
  fixture, skipped trust command, child process crash, or process-tree leak.
- An app can write a passing receipt and immediately crash, or report a later
  playback error after initial success; both must invalidate package proof.
- A process can remain alive without opening the fixture or entering a playing
  state; process survival is not playback proof. A playback receipt must be
  produced by the env-gated probe inside the candidate app and bound to this
  run/version/fixture. Normal launches never activate the probe.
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

## Repeatable desktop E2E commands

Generate one stable WAV/SRT pair per platform runner:

```powershell
node scripts/platform-release-smoke.js fixtures `
  --output test-results/e2e/windows/fixtures `
  --report test-results/e2e/windows/fixture-report.json
```

Run real-player proof on each desktop host. Set `DACX_E2E_REPORT` to a unique
OS/version path; do not reuse another host's report.

```text
DACX_E2E_FIXTURE=<fixture>/release-smoke.wav
DACX_E2E_VERSION=<version>
DACX_E2E_RUN_ID=<unique-run-id>
DACX_E2E_REPORT=test-results/e2e/<os>/desktop-playback.json
fvm flutter test integration_test/platform_release_smoke_test.dart -d <windows|macos|linux>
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
  --fixture <fixture>/release-smoke.wav \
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
`passed`. Only a fresh receipt from the candidate app's env-gated probe, with
duration, playing state, matching version/run ID/fixture, no error, and passing
native-library evidence can complete playback proof. The package harness and
draft verifier also validate the reported FFmpeg version; a legacy receipt
without `checks.nativeLibraries` is not release proof.

For sandboxed macOS packages and Flatpak, the fixture must be readable and the
playback receipt directory writable **inside the app sandbox**. Repository-local
paths are not automatically accessible. For example, place the fixture in
Downloads/Music and the receipt in a dedicated Pictures subdirectory (these are
already permitted by the shipped entitlements/manifest). Keep the host harness's
`--report` in `test-results/release-proof/<version>/`; do not relax sandbox
permissions just to get a passing smoke result.

`--extract` prepares MSI administrative installs, macOS DMG/ZIP bundles, and
Linux tarballs and debs into report-local staging. Linux AppImage launches
directly on Linux. Flatpak requires the exact ref and candidate/installed
commit binding below; rpm install policy stays outside the harness.

Prove all eight shipped formats before release: Windows MSI, macOS DMG and ZIP,
and all five Linux formats below. Use the generic command separately for macOS
DMG and ZIP; do not reuse a DMG proof for ZIP bytes. The draft verifier requires
each format and ignores playback receipts, not missing package proof.

Prove every Linux artifact on a Linux host before release. Generate fixtures
first and supply a fresh candidate-app receipt on each run:

```text
node scripts/platform-release-smoke.js package --platform linux \
  --artifact release/Dacx-Linux-x86_64.AppImage \
  --fixture <fixture>/release-smoke.wav \
  --expected-sha256 <64-hex-digest> \
  --signature release/Dacx-Linux-x86_64.AppImage.asc \
  --checksums release/SHA256SUMS-Linux-x86_64.txt \
  --proof-metadata <release-proof.json> \
  --version <version> \
  --playback-report test-results/release-proof/<version>/appimage-playback.json \
  --report test-results/release-proof/<version>/linux-appimage.json
node scripts/platform-release-smoke.js package --platform linux \
  --artifact release/Dacx-Linux-amd64.deb \
  --extract \
  --fixture <fixture>/release-smoke.wav \
  --expected-sha256 <64-hex-digest> \
  --signature release/Dacx-Linux-amd64.deb.asc \
  --checksums release/SHA256SUMS-Linux-x86_64.txt \
  --proof-metadata <release-proof.json> \
  --version <version> \
  --playback-report test-results/release-proof/<version>/deb-playback.json \
  --report test-results/release-proof/<version>/linux-deb.json
node scripts/platform-release-smoke.js package --platform linux \
  --artifact release/Dacx-Linux-x86_64.flatpak \
  --launcher flatpak --launch-arg run --launch-arg <candidate-full-ref> \
  --fixture <sandbox-readable-fixture>/release-smoke.wav \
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
  --fixture <fixture>/release-smoke.wav \
  --expected-sha256 <64-hex-digest> \
  --signature release/Dacx-Linux-x86_64.tar.gz.asc \
  --checksums release/SHA256SUMS-Linux-x86_64.txt \
  --proof-metadata <release-proof.json> \
  --version <version> \
  --playback-report test-results/release-proof/<version>/tar-playback.json \
  --report test-results/release-proof/<version>/linux-tar.json
node scripts/platform-release-smoke.js package --platform linux \
  --artifact release/Dacx-Linux-x86_64.rpm \
  --executable <candidate-installed-dacx> \
  --fixture <fixture>/release-smoke.wav \
  --expected-sha256 <64-hex-digest> \
  --signature release/Dacx-Linux-x86_64.rpm.asc \
  --checksums release/SHA256SUMS-Linux-x86_64.txt \
  --proof-metadata <release-proof.json> \
  --version <version> \
  --playback-report test-results/release-proof/<version>/rpm-playback.json \
  --report test-results/release-proof/<version>/linux-rpm.json
```

Install the candidate rpm outside the harness and record its installed executable
SHA-256 in proof metadata (`executableSha256`); an unrelated executable is not
package proof.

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

Run on **Windows (MSI or debug)**, **macOS 15+**, and **Linux**: prefer **AppImage** (ideally via [AppManager](https://github.com/kem-a/AppManager)) plus optionally one deb/rpm. Use a short local audio file, a video file, and an `.m3u` / `.pls` with 2+ entries.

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

## OS chrome

- [ ] Media session / Now Playing / SMTC / MPRIS shows title + artwork and responds to play/pause
- [ ] Media-session artwork: play a file with embedded cover art; OS chrome shows art (not blank/stale from a prior track)
- [ ] Display does not sleep while video plays (idle inhibit); leave playing ≥1-2 min
- [ ] Windows: Jump List recents + taskbar progress while playing
- [ ] macOS: File menu + Dock menu New Window / Open; Open Recent → Clear Menu
- [ ] Linux AppImage: Check for Updates mentions AppManager and/or replacing the AppImage; deb/rpm shows package guidance (not “portable”)
- [ ] Linux AppImage/tar/Flatpak play a local file **without** installing distro libmpv. deb/rpm still need the distro package.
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
- [ ] Check for Updates opens a sensible path (self-update on Win MSI / macOS Applications; Linux package guidance)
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
- [ ] Empty state at 480×320: no overflow; Reopen Last and recent list hidden on a fresh profile, shown after opening a file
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

## Trust smoke

- [ ] Unsupported / unsafe paths (e.g. credential URLs) are refused with feedback
- [ ] Screenshot save works when media is playing
- [ ] Media Info shows title / artist / album when tags are present
- [ ] macOS: updated app remains Developer ID signed / Gatekeeper-happy after self-update
- [ ] Windows release build: MSI passes Ed25519 manifest, SHA-256, and configured Artifact Signing publisher checks
