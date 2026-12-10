# Beta 2 storage persistence failure inventory

Scope: persistence findings 2, 3, and 4 from the approved beta.2 audit.

- Finding 2: the Windows/Linux merging preferences store only serialized
  writes inside one isolate. Two Dacx processes could both read the same JSON
  file, change different keys, and rename their results so one key was lost.
- Finding 3: resume-position migration saved asynchronously, then removed the
  legacy `resume_positions_v2` value in the same turn. A failed or delayed
  save lost the only copy, and exit did not join the migration.
- Finding 4: a stale window could write its whole resume cache after another
  window cleared history, and an LRU touch could reinsert a cleared key.
  Clear also ran outside the save lane, so an in-flight save could land after
  the clear, and clear failures were swallowed.

## Stored formats and compatibility

- Preferences keep the legacy file name (`shared_preferences.json`), the
  `flutter.` key prefix, and the legacy JSON object layout.
- Resume positions keep the existing `{"v":1,"entries":{path:{p,t}}}` file
  layout. Raw legacy maps (`{path:{p,t}}`) are still readable. No schema bump
  is required because finding 4 is solved by writing only explicit changes and
  by making access-only touches non-creating.
- A missing or empty file is empty. A non-object or malformed JSON value is a
  decode error. Preferences reads throw `FormatException`; a preferences write
  over a corrupt file falls back to the last map this store read. Corrupt
  resume files load as empty and are replaced by the next successful save.
- Wrong-typed values are ignored by typed readers and by resume decode.

## Lock placement and lifetime

Lock files are advisory OS-lock sidecars, not the data file. By default the
sidecar is `<target-basename>.lock` in the target's canonical parent
directory. The existing parent directory is resolved through symlinks where
possible so two path aliases for the same directory share one lock. The target file itself is deliberately not
resolved: the lock must not follow the target inode across an atomic rename.

The sidecar therefore shares the target's filesystem, permissions and
lifetime. It does not move when the target is atomically replaced, deleting or
clearing the target cannot delete the active sidecar, and two processes with
different `TMPDIR`/`TEMP` values still contend on the same target. Lock
sidecars are intentionally never deleted; a crash releases the OS lock and the
empty sidecar may stay behind. Tests may provide an explicit scratch lock
directory, but that only changes where the sidecar lives, not whether it is
stable across target replacement.

## Failure inventory

### Finding 2: preferences read-modify-rename

1. Two processes read the same map and write different keys. Without a
   cross-process lock, the later rename drops the other key.
2. Two writes in one process overlap. POSIX advisory locks are per process, so
   the OS sidecar alone cannot serialize two callers in the same process.
3. The target is atomically renamed while another process waits on a lock
   attached to the old target inode.
4. The target is deleted while a lock is active. Deleting the sidecar would
   let a third process create a new inode and lock concurrently.
5. The process crashes while holding the lock. The OS must release the lock
   without one caller having to unlink the sidecar.
6. The file is corrupt, missing, empty, or written by the legacy plugin.
   Recovery and the legacy prefix/layout must not change.
7. A failed lock or write must keep the old behavior of returning `false` and
   leaving the last readable map available for the next repair write.
8. A stale temp file from a crash must not shadow the target.

### Finding 3: resume migration

9. The new file write fails. The legacy prefs key must remain readable.
10. The legacy key is removed before the file write is durable. A crash then
    loses every resume position.
11. The failed migration is retried on a later flush. It must not need an app
    restart, and repeated failure must not produce an unhandled future error.
12. The app exits while migration is queued or in flight. Exit flush must
    await the migration before allowing shutdown.
13. The user changes or clears resume positions while migration is in flight.
    The stale migration result must not overwrite the newer cache or disk
    value.
14. The new-store write succeeds but removing the legacy prefs key fails.
    The store must not redo data loss; removal is retried and the failure is
    observable.
15. A malformed or empty legacy key still follows the same rule: write the
    new store successfully first, then release the legacy value.

### Finding 4: clear and stale windows

16. Window A has a stale cache. Window B clears history. A saves an unrelated
    key. A's other cached entries must not be resurrected.
17. A's stale LRU touch for a cleared key arrives after the clear. A touch may
    update an existing entry but must never create one.
18. A clear runs while a save is in flight. The save must finish first and the
    clear must run after it, including when the save is delayed behind another
    process.
19. A save is requested after a clear is queued. It must land after the clear,
    not before it.
20. A clear fails. Memory must not report silent success: the failure stays
    observable through `SettingsService.resumePersistenceError`, the pending
    clear through `resumeClearPending`, and a later flush retries. Existing
    data is not deleted first.
21. Two windows save different keys at the same time. Both keys survive, and
    the later explicit save wins for the same key via wall-clock/refresh
    timestamps.
22. Retries after a failed save or clear must keep explicit changes/removals
    queued rather than dropping them.
23. A newer removal arrives while a save is blocked and then fails. Requeueing
    the failed save must not resurrect the removed key when the retry runs.
24. A clear arrives while a save is blocked and then fails. The retry must run
    the clear without requeueing the pre-clear saves/touches after it.
25. A newer save that arrives after a removal or clear must still be the value
    that survives the retry; failure handling must follow operation order, not
    snapshot order.
26. Debounce and exit-flush behavior stays intact: an idle flush is write-free,
    800 ms debounce still coalesces, and exit joins timer-started saves.
27. The resume file remains readable by v1 readers after merge, touch, clear,
    and migration.
28. Window A caches position 10s. Window B explicitly saves 45s. A then
    touches with a newer access timestamp. Every touch implementation must keep
    the disk position at 45s and advance only the access timestamp; a later
    touch must not replay the stale cached position.
29. A stale touch for a key another window cleared must still not recreate it,
    and the access timestamp update must still improve LRU ordering.
30. On case-insensitive macOS/Windows, two target spellings for one adjacent
    sidecar must share the same in-process queue identity. The actual sidecar
    path remains unchanged, and resolving an existing parent symlink must keep
    the stable sidecar path for directory aliases.

## Scenario map

| ID | Scenario | Process model |
| --- | --- | --- |
| S1 | Different process `TMPDIR` values still contend through the adjacent sidecar; distinct keys both survive | separate Dart processes |
| S2 | Same-process preferences contention, legacy format, corruption fallback, persistent adjacent sidecar | test process |
| S3 | Two processes save different resume keys at one barrier | separate Dart processes |
| S4 | Migration save fails, legacy retained, retry and restart succeed | test process with fault store |
| S5 | Clear during an in-flight save blocked on a cross-process lock | test process + OS lock holder |
| S6 | Stale second window saves an unrelated key after first clears; stale touch does not reinsert | test process, two services |
| S7 | Stale two-process store touches a cleared key and saves an unrelated key | separate Dart processes |
| S8 | Clear failure is observable, retains data, and retries successfully | test process with fault store |
| S9 | Debounce and flush semantics preserved | test process, fake clock |
| S10 | Legacy/corrupt resume formats and wrong-type values remain readable | test process |
| S11 | Newer removal during a failing save is not overwritten by the retry | test process with gated fault store |
| S12 | Clear during a failing save does not let pre-clear saves land afterward | test process with gated fault store |
| S13 | Stale touches keep disk positions, advance LRU timestamps, and do not recreate cleared keys | test process, file and prefs stores |
| S14 | Case-alias queue identity and parent-symlink sidecar stability | test process, case-sensitive conditional |

The separate-process worker is `test/support/beta2_storage_worker.dart`. It
imports the pure-file store in `lib/services/resume_position_file_store.dart`,
not the Flutter `SharedPreferences` implementation. It refuses to run unless
`DACX_BETA2_WORKER=1`, a marker matching `DACX_BETA2_SCRATCH_TOKEN`, an
explicit scratch directory, and `DACX_BETA2_SCRATCH_ROOT` (the parent-captured
system temporary root, deliberately not the child's `Directory.systemTemp`)
are supplied. The test locates the Dart SDK from
`FLUTTER_ROOT`, the running Flutter tester, or `DACX_E2E_DART`; it never points
the worker at a real user data directory, even when a scenario changes
`TMPDIR`/`TEMP` to prove sidecar placement is independent of temp paths.

The report is written as `test-results/e2e/<os>/beta2-storage-report.json`
with schema `dacx.e2e.beta2-storage.v1`, version `1.1.0-beta.2`, every
expected scenario ID, per-ID results, and `status: failed` if any scenario did
not emit a pass.

Acceptance commands:

```
fvm flutter test --reporter compact test/e2e/beta2_storage_e2e_test.dart
fvm flutter test --reporter compact test/e2e/audit6_storage_regressions_e2e_test.dart test/e2e/audit7_regressions_e2e_test.dart test/e2e/audit12_settings_e2e_test.dart test/e2e/release_settings_flush_e2e_test.dart
```

Each command is separate; do not chain them.

## Explicit non-goals

- No new package dependency and no broad settings-schema migration.
- No tombstone/generation field is added to the resume file. A generation is
  only necessary if stale whole-cache writes remain possible. After this
  change a save carries just explicit changes and removals, a touch cannot
  create a key, and a clear runs under the same cross-process lock. A write
  ordered after a clear is therefore a new explicit user save, not a stale
  resurrection. A future whole-cache writer would need a generation/tombstone
  field to distinguish those cases.
- Lock sidecars are not secrets and contain no user data.
