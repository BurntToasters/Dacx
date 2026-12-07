# Audit 11 E2E failure inventory

Each mode id `M<finding>.<k>` below maps to a test in the
`test/e2e/audit11_*_e2e_test.dart` files. Each test file writes a JSON
report via `test/support/audit11_report.dart` (`Audit11Report`, a subclass of
`Audit9Report`), and the report lists every mode id that passed. The report is
written to `test-results/e2e/<os>/audit11-<area>-report.json` with schema
`dacx.e2e.audit11.v1`. The regression tests must fail if the corresponding lib
fix is reverted.

## Finding 1: empty-state recents (area `empty-state`)

- M1.1 The recent rows do not share one left edge and one width.
- M1.2 A row title differs from `PlayableSource.displayName`, or the tooltip is not the exact stored string.
- M1.3 The location of a file in a folder is not the name of its parent folder.
- M1.4 A file directly in a root (for example `/track.mp3`) shows a location.
- M1.5 A UNC path (`\\server\share\dir\file.mp3`) shows the wrong location instead of `dir`.
- M1.6 A URL shows a location other than its host.
- M1.7 An audio row does not show the music icon, a video row does not show the movie icon, or a URL row does not show the link icon.
- M1.8 Reopen Last is still inside the secondary button row, is missing when there are recents, or is present without recents.
- M1.9 A narrow parent with long titles or locations overflows.
- M1.10 A tap does not pass the exact stored string to `onOpen`, or a row is tappable when `onOpen` is null.
- M1.11 Enter or Space on a focused row does not open it, or opens it more than once.
- M1.12 More than five recent rows are shown, in the normal or the compact layout.
- M1.13 The hero icon does not shrink when there are recents, or shrinks when there are none.
- M1.14 `RecentEntryPresentation.fromStored` throws on empty or whitespace input.
- M1.15 A URL with a video extension is classed as video instead of URL.
- M1.16 In the compact layout (height under 520) a recent row is taller than 32 px, or in the normal layout a row is not 36 px tall.

## Finding 2: dock recents (area `dock`)

- M2.1 The recent-files caret is not directly right of Reopen Last (another control or a gap over 2 px sits between them), or it is wider than 28 px.
- M2.2 The caret shows with no recents, or Reopen Last is missing when there are no recents.
- M2.3 Open File, Open Folder, or Open URL is out of order, or sits after Reopen Last.
- M2.4 A full-bar recent item shows the wrong icon for audio, video, or URL, or shows no icon.
- M2.5 A full-bar recent item title differs from `PlayableSource.displayName`.
- M2.6 Selecting a full-bar recent item does not pass the exact stored string to `onRecentFileSelected`.
- M2.7 A compact overflow recent item loses its icon, its `compact-recent-` key, or its callback.
- M2.8 More than ten recents are listed, in the full bar or the compact menu.
- M2.9 A very long recent title overflows the menu, in the full bar or the compact menu.
- M2.10 `recentEntryIcon` returns a different icon than the empty-state row shows for the same kind.
- M2.11 The gap between Open URL and Reopen Last is not 8 px.
- M2.12 The caret icon colour is not the theme's `onSurfaceVariant` (the colour of the neighbouring icon buttons), or its hover highlight is not rounded.

## Finding 3: queue footer (area `queue-footer`)

- M3.1 The footer takes more than one row at the default drawer width, with an empty or a filled queue.
- M3.2 The "Add files…" label is missing, or tapping the button does not call `onAddFiles`.
- M3.3 Open Folder or Open Playlist loses its key or tooltip, or passes `playNow` other than "queue is empty".
- M3.4 Save Playlist or Remove Missing shows on an empty queue, is missing on a filled one, loses its key or tooltip, or calls the wrong callback.
- M3.5 The footer overflows at text scale 1.0, 1.5 or 2.0.
- M3.6 Open Folder still shows `Icons.create_new_folder`.

## Finding 4: open icons (area `open-actions`)

- M4.1 Open File in the full bar, the compact bar or the empty state does not show `Icons.file_open_outlined`, or a dock Open File button lacks key `open-file-transport-button`.
- M4.2 Open Folder in the full bar, the compact overflow menu or the empty state does not show `Icons.folder_open`.
- M4.3 `Icons.create_new_folder` is still used under `lib/`.
- M4.4 Two different actions in the full bar's left cluster show the same icon.

## Finding 5: recents menu placement (area `open-actions`)

- M5.1 With the bar at the bottom of a 1000x800 window, a recent menu item extends below the caret's top edge, for 1, 4 or 10 recents.
- M5.2 The menu's left edge is more than 8 px from the caret's left edge.
- M5.3 In a window too short for the menu, opening it throws or places an item off screen.
- M5.4 Selecting an item no longer passes the exact stored string.

## Finding 6: emphasis colours (area `emphasis`)

- M6.1 A token's alpha differs from 0.88, 0.74, 0.60, 0.40, 0.08, 0.04 (`textStrong`, `textMedium`, `textMuted`, `textFaint`, `hoverFill`, `subtleFill`).
- M6.2 A file under `lib/` other than `lib/theme/emphasis_colors.dart` applies `.withValues(alpha:` to `onSurface`, on one line or split over lines.
- M6.3 A sampled widget does not use its token: audio title (`textStrong`), audio artist (`textMedium`), audio caption (`textMuted`), empty-state Recent label (`textMuted`), recent-row location (`textMuted`), recents list fill (`subtleFill`), queue drag handle (`textFaint`).

## Finding 7: file picker (area `file-picker`)

- M7.1 `fromDirectoryUri` keeps the trailing separator of `file:///Users/x/Music/`, or strips the root `/`.
- M7.2 A Windows drive folder, a drive root (`file:///C:/` must give `C:\`) or a UNC folder (`file://server/share/dir/` must give `\\server\share\dir`) decodes wrong.
- M7.3 A schemeless URI from `Uri.directory(r'\\server\share\dir', windows: false)` does not give back the original string, or a folder name with a space or `%` is not decoded.
- M7.4 Null, an empty path or a non-file scheme (`content://...`) does not return null.
- M7.5 `player_file_pickers.dart` or `settings_screen.dart` still calls `getDirectoryPath(`, or `saveFile` still gets `type:` or `allowedExtensions:`.
- M7.6 Open Folder on the real player screen no longer asks the platform picker exactly once, or opens a path different from the one the picker returned.
- M7.7 Choosing the screenshot folder in Settings stores nothing, or stores a path with a trailing separator.

## Finding 8: silent catches (area `error-handling`)

- M8.1 A `catch (_) { }` with an empty, comment-free body exists under `lib/`.
- M8.2 A `.catchError((_) { })` with an empty, comment-free body exists under `lib/`.
- M8.3 A logged site lost its event: `self_update_partial_download_delete_failed`, `self_update_cache_clean_failed`, `self_update_cancel_cleanup_failed` (in `self_update_service.dart`); `media_session_quit_prevent_close_failed`, `media_session_set_volume_failed`, `media_session_raise_failed`, `media_session_quit_destroy_failed` (in `media_session_coordinator.dart`); `source_load_autoplay_failed` (in `source_load_coordinator.dart`).
- M8.4 A fix changed control flow. Proof is the existing suites staying green: `test/services/self_update_*_test.dart`, `test/e2e/audit9_updater_e2e_test.dart`, `test/e2e/audit9_media_session_e2e_test.dart`, `test/e2e/audit7_regressions_e2e_test.dart`, `test/services/settings_service_test.dart`.

## Finding 9: macOS script pipelines

- The failure modes are in `scripts/mac-entitlement-check.failures.md`, and the test is `scripts/mac-entitlement-check.e2e.test.js`.

## Finding 10: file structure (area `structure`)

- M10.1 `lib/main.dart`, `lib/screens/player_screen.dart`, `lib/screens/settings_screen.dart`, `lib/services/settings_service.dart` or `lib/services/self_update_service.dart` is longer than 1000 lines.
- M10.2 Any Dart file under `lib/` outside `lib/l10n/` is longer than 1100 lines.
- M10.3 A guard that reads one source file stops covering code that moved to a part. The test follows the `part '...';` lines of `main.dart`, `settings_service.dart` and `player_screen.dart`: no part of the first two contains a bare 480, 320, 240 or 135 (audit 9 M44.4); no part of `player_screen.dart` contains `_mediaSurfaceTapTimer` or matches `initialDirectory:\s*_settings\.lastOpenDirectory` (audit 9 M16.3, M15.6).
