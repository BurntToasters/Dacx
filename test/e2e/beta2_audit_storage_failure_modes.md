# Beta.2 audited storage regression inventory

Scope: the storage findings that remain after the beta.2 persistence audit.

- **F-A1 Stale recents add resurrects a clear.** Window B caches the recents
  list, window A clears it, then B adds one file. B must merge its one new path
  into the latest on-disk list, not write its stale whole cache.
- **F-A2 Stale recents add drops newer entries or the cap.** B caches an empty
  list while another process has already stored recent files. B's add must keep
  the newest on-disk entries, deduplicate the added path, retain the bookmark
  covering the added/newest paths, prune orphan bookmarks, and enforce
  `SettingsService.maxRecentFiles`.
- **F-A3 Stale recents clear leaves bookmarks.** B's recents cache is empty.
  Another process stores recents and a bookmark. B clears. The latest on-disk
  recents and their bookmarks must be removed, not just keys B happened to have
  cached.
- **F-A4 Legacy resume key removal is stuck after a failed remove.**
  `SharedPreferences.remove` evicts its in-memory cache before the platform
  remove completes. A failed platform remove must leave the retry marker set so
  the next flush removes the key from disk even though `containsKey` now lies.
- **F-A5/F-A6 Schema v1 migration is not durable.** The v1 -> v2 migration must
  retain `resume_positions_v1` when the destination write returns false or
  throws, must not stamp `settings_schema_version`, and must retry on the next
  flush without reconstructing state from an evicted cache.
- **F-A7 Negative schema index.** A stored `settings_schema_version < 0` is a
  baseline install. It must run the migration chain from version 0 instead of
  indexing the migration list with a negative value.
- **F-A8/F-A9 Deferred write failure loses the newest value.** A deferred
  settings write that returns false or throws must keep the newest pending
  value, expose the failure, end the flush instead of spinning, and retry on the
  next flush (a newer value wins over the failed snapshot).
- **F-A10 Reset clear failure is swallowed.** `resetAll()` must throw when the
  platform reports that the preference clear failed. The dialog handling for
  that failure is owned by the settings UI change.
- **F-A11/A12/A13 Schema-to-file migration ordering.** Starting from an absent,
  zero, or one schema marker with legacy `resume_positions_v1`, the file-store
  migration must see the converted v2 data on first play, write it on flush,
  and not require a restart. The constructor starts schema migration
  asynchronously, so it must not race the file-store migration.
- **F-A14 Premature file migration and v2 resurrection.** If the v2 schema
  destination returns false, the file store must stay empty. A retry that later
  succeeds must migrate once, remove both legacy prefs keys, and leave no
  resurrectable `resume_positions_v2` key.
- **F-A15 Reset clear failure loses schema recovery state.** `_prefs.clear()`
  evicts the prefs cache before the platform reports false. Pending schema
  scratch/source must survive that failure so a later flush can finish.
- **F-A16 Deferred failure requeues after reset.** Reset must await an in-flight
  deferred write before clearing pending state. Otherwise a later platform
  failure requeues the canceled value and a subsequent flush resurrects it.
- **F-A17/A18/A19 macOS stale recents.** The macOS platform store has no
  merging operation. Recents add/clear/prune must serialize under a stable
  sidecar lock in the existing instance-flag directory, reload the platform
  store inside that lock, transform the latest list, await the write/remove,
  and re-sync the prefs cache. A stale add must not resurrect a clear; a stale
  clear must prune externally written bookmarks; a stale prune must keep
  entries another process added.
- **F-A20 Failed reload after a committed prune.** The Windows/Linux prune
  operation commits `result.value` even when the follow-up reload fails. The
  fallback must decode that committed value; using an empty list instead prunes
  the bookmarks of surviving entries.
- **F-A21 Reset cache rebuild during awaits.** Reset invalidates caches before
  awaiting resume/schema work. A listener or rebuild can read settings during
  those awaits and refill the recent-files, EQ, keybind, or resume caches;
  caches must be invalidated again after the successful platform clear and
  before notification.
- **F-A22/A23 Prune is outside the recents lane.** macOS existence checks plus
  write, and the merging-store prune, must run inside the tracked recents lane.
  Otherwise reset can clear prefs while prune is still checking/writing and a
  late prune can republish pre-reset history.
- **F-A24/A25 Delayed schema migration loses completed edits.** A save, remove,
  or clear made while the v1 destination is gated must still win after its
  resume flush has completed. Keep the removal/clear journal until the schema
  handoff, overlay pending edits, retain completed post-clear file entries when
  the clear is already durable, and delete any v2 key created after a clear so
  a restart cannot resurrect cleared history.

## Recents scope

Windows/Linux use the `MergingPreferencesStore` atomic `updateValue` operation.
macOS uses `StorageFileLock` plus `SharedPreferences.reload()` against the real
platform store; the source check confirms `SharedPreferencesFoundation` reads
the current native values for every `reload`. The lock sidecar is
`recent_files.lock` under the existing `InstanceModeService` flag directory, so
tests can inject a temporary directory and user data stays isolated. Mock
in-memory stores keep the synchronous fallback unless the macOS path is
explicitly enabled for tests.

## Required proof

| ID | Scenario |
| --- | --- |
| A1 | Separate process clears recents after B cached them; B's add stores only B's path and keeps its bookmark while pruning the cleared bookmark. |
| A2 | B cached an empty list; another store writes 20 recents plus bookmarks; B adds one path; result is 20 entries headed by the new path, newest kept, oldest/bookmark pruned. |
| A3 | B cached an empty list; another store writes recents/bookmark; B clears; disk recents and bookmark are both gone. |
| A4 | First legacy-prefs remove fails after cache eviction; a later flush removes the still-present platform key. |
| A5 | v1 destination returns false; source and absence of schema stamp survive one flush; a later flush writes v2, removes v1, and stamps the schema. |
| A6 | v1 destination throws; same retention/retry proof. |
| A7 | Stored schema index -1 runs from baseline and reaches current without a range error. |
| A8 | Deferred volume false failure exposes an error and pending value; a newer value is what the next flush persists. |
| A9 | Deferred volume throw failure exposes an error; the next flush persists the retained value. |
| A10 | `resetAll()` surfaces a false platform clear as a thrown failure. |
| A11 | Absent schema + v1 + real file store: first play sees the legacy position; flush writes the file and removes both legacy prefs keys; restart reads it. |
| A12 | Schema 0 + v1 + real file store: same first-play/flush/restart proof. |
| A13 | Schema 1 + v1 + real file store: same first-play/flush/restart proof. |
| A14 | Schema 1 destination false: file store stays empty; retry migrates once, removes v1/v2, stamps schema, restart reads it. |
| A15 | Reset with destination false and clear false: schema scratch remains pending; a later flush migrates and stamps. |
| A16 | Reset joins a gated failing deferred volume write; the value is not requeued and a later flush does not resurrect it. |
| A17 | macOS reload-and-lock add after an external clear writes only the new path and leaves the sidecar in the injected flag directory. |
| A18 | macOS reload-and-lock clear removes externally written recents and their bookmark. |
| A19 | macOS reload-and-lock prune applies missing paths to the externally updated latest list instead of dropping its new entries. |
| A20 | Merging prune reload failure keeps the committed `result.value` list and retains the surviving entry's bookmark. |
| A21 | Reset completes after caches were rebuilt during its awaits; recent-files, EQ, keybinds, and resume caches are invalidated before notification. |
| A22 | macOS prune gated before its platform write: reset does not clear until the prune lane settles; final recents are empty. |
| A23 | Merging prune gated inside `updateValue`: reset joins the whole lane and does not start prefs clear while the prune is unsettled. |
| A24 | Schema-1 destination gated; a save and removal flush completely before schema handoff; newest save wins, removed path stays gone, restart agrees. |
| A25 | Schema-1 destination gated; clear flushes, then a post-clear save flushes; handoff keeps the completed new save immediately, deletes the late-created v2 key, and restart shows the new save with the old one absent. |

The report is written as
`test-results/e2e/<os>/beta2-audit-storage-report.json` with schema
`dacx.e2e.beta2-audit-storage.v1`. It lists every expected ID, passed IDs, and
missing IDs; any missing ID makes the report fail closed.

Acceptance command:

```sh
fvm flutter test --reporter compact test/e2e/beta2_audit_storage_e2e_test.dart
```

The separate-process helper is
`test/support/beta2_audit_storage_worker.dart`. It refuses to run unless the
explicit scratch marker and parent scratch root match the harness values.
