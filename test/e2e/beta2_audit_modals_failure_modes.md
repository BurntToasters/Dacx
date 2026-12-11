# Beta.2 audit: modal / track ownership failure inventory

Area: update modal route ownership, Settings entry while a blocking modal is
active, track/chapter/audio/subtitle snapshot ownership across playback
generation changes, and Settings reset failure handling.

Artifact: `test-results/e2e/<platform>/beta2-audit-modals-report.json`
(schema `dacx.e2e.beta2.audit-modals.v1`).

## Update progress modal

- **AM-1 (delivery while covered):** a Settings route can be pushed above the
  progress dialog by global Ctrl+, or the native macOS Preferences menu item.
  The dialog then calls `Navigator.pop(result)`, which pops Settings and gives
  Settings' future the result. The update dialog stays open and its future
  never receives the result. The fix must complete the dialog's exact route,
  preserve the result exactly once, and leave the covering Settings route
  alone. This is the "update handoff result never reaches
  `triggerUpdateAction` / app never exits" regression.
- **AM-2 (failure dialog buttons + single result):** the manual-download and
  close actions on the failed-update dialog also pop the top route. If another
  route is above, they exhibit the same misdelivery. Progress completion,
  manual-download, and close paths must also not complete the dialog route
  more than once.
- **AM-3 (blocked Settings entry):** while the update modal is active, a
  Settings entry from Ctrl+, / native Preferences must not push an unrelated
  Settings route above it.
- **AM-4 (intentional Settings shortcuts and dedup):** normal Ctrl+, when no
  blocking modal is present must still open Settings, and repeated Ctrl+,
  must preserve the existing single-Settings dedup.

## Track / audio / subtitle / chapter ownership

Scenario: a picker is opened against source A. While the picker is open,
playback auto-advances to source B. The user then confirms a selection from A.

- **AM-5 (audio):** `audioPickerRequest` captures A's list but not the load
  generation. `selectAudioTrackFromPicker` then applies A's track id to B.
- **AM-6 (audio + mix):** `_disableMixForManualTrackSelection` awaits
  `setProperty` and an optional source reload. A generation change during
  those awaits must abort before `setAudioTrack`, not apply A's track to B.
- **AM-18 (mix reload ownership):** the intentional mix reload must return the
  generation it started, not whichever generation is current when it finishes.
  A same-file reopen during the reload (or an A→B→A auto-advance) allocates a
  newer generation with the same path; equality of path alone must not let the
  old picker selection adopt that newer generation.
- **AM-7 (disposed):** a selection completing after widget disposal must not
  call the player service, mutate UI state, or show OSD/snackbars.
- **AM-8 (subtitle):** `subtitlePickerRequest` / selection have the same stale
  snapshot bug, including writing `subtitlesVisible` / remembered ids for B.
- **AM-9 (chapter):** `showChaptersDialog` captures A's chapter list, waits for
  `pickChapter`, then calls `jumpToChapter` with an index from A against B.
- **AM-10 (external audio picker):** `pickExternalAudio` captures a file path
  and then awaits bookmark capture and engine add. If playback advances
  meanwhile, the external file is added to B and an OSD/snackbar claims it
  loaded.
- **AM-11 (external audio bookmark await):** validation must be repeated after
  `captureBookmark`; an auto-advance during that await must abort.
- **AM-12 (external subtitle picker):** `pickExternalSubtitle` has the same
  file-path ownership bug as external audio.
- **AM-19 (attachment engine serialization):** `PlayerService._addTrack`
  awaits `track-list/count` before issuing `audio-add`/`sub-add`. A source
  load can switch the engine during that await even when the controller's
  entry generation was current. The whole attachment call must occupy the
  playback load queue and re-check the generation inside the queued callback:
  a source load queued during attachment waits for the native command, while
  an attachment queued behind a newer source is discarded instead of being
  redirected to that source.
- **AM-13 … AM-15 (current generation):** all of the above must still apply
  when the generation is unchanged, so validation cannot simply reject every
  picker result.

## Settings reset failure

- **AM-16 (failure):** `SettingsService.resetAll` can throw when resume
  positions cannot be cleared or when preference clearing fails. The reset
  callback currently awaits it without a catch, then always clears the Windows
  Jump List / stored error log and shows "Settings reset to defaults." On
  failure it must instead show a localized failure message, keep shell lists
  intact, and not announce success.
- **AM-17 (success):** a successful reset must still clear shell lists, clear
  the error log, and show the success snackbar exactly once.

## Regression coverage

`beta2_audit_modals_e2e_test.dart` maps every item above to AM-1 … AM-19.
