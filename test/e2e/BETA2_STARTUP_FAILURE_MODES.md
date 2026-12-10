# Beta.2 finding 6 startup failure modes

Scope: startup handoff only. The app shell must be shown without waiting for CLI
source filesystem I/O. Source loading keeps its existing asynchronous validation
and queue behavior.

## Invariants

- `main()` performs no synchronous filesystem existence check for CLI arguments
  on the UI isolate before `runApp`.
- Argument sanitation is pure: it validates text, schemes, Windows drive/UNC/
  device rules, `--new-instance`, options, blanks, quotes, `file:` URIs, POSIX
  colon names, and `maxQueueItems` without touching the filesystem.
- Existence filtering stays in the existing asynchronous source-load path, which
  uses `PathProbe` and exact queue order.
- The existing synchronous `CliArgsPolicy.parse` API keeps filtering missing
  files for current callers/tests, and still rejects unsafe arguments before any
  `fileExists` call.
- A failed or pending source probe/load must not crash the shell or leak an
  exception during dispose.

## Failure inventory and E2E checks

1. **F1 stale-mount stat before first frame**
   - Cause: `CliArgsPolicy.parse(fileExists: File.existsSync)` in `main()`.
   - Check: `B2S.3` proves the startup handoff accepts a missing path without
     calling a file API; `B2S.5` proves the widget shell and its first frame are
     visible while the source load is still blocked.
2. **F2 unsafe argument reaches the filesystem**
   - Windows UNC/device/protocol/colon and NUL arguments must be rejected before
     any existence probe.
   - Check: `B2S.2` uses a recording/throwing probe. It must never be called for
     the rejected list, and `sanitize` must return no entries.
3. **F3 order, colon names, URLs, and queue cap regress**
   - Check: `B2S.1`/`B2S.3` assert input order, POSIX colon names, http(s) URL
     acceptance, `--new-instance`/option/blank skipping, and `maxItems` capping.
4. **F4 empty or all-rejected arguments break startup**
   - Check: `B2S.3` asserts `initialFile == null` and an empty queue for `[]`,
     blanks, options, and the new-instance flag.
5. **F5 handoff silently drops candidates before async validation**
   - Sanitized missing paths must reach the existing loader so it can log/prune
     and surface the same open outcome asynchronously.
   - Check: `B2S.3` includes a missing first argument and asserts it is handed off.
6. **F6 shell waits for pending source I/O**
   - Check: `B2S.5` pumps the real `PlayerScreen` shell with a player `open()`
     held on a `Completer`. The first-frame callback, title bar, and shell are
     asserted before the open completes.
7. **F7 failed source probe crashes or blocks the shell**
   - Check: `B2S.6` releases a throwing `open()` and asserts the shell remains
     and no test exception escapes.
8. **F8 dispose while a probe/load is pending leaks an error**
   - Check: `B2S.7` disposes the shell while `open()` is blocked, then releases it
     with a failure and asserts no exception is reported.
9. **F9 synchronous parse API behavior changes**
   - Check: `B2S.4` keeps missing-file filtering, URL pass-through without a
     probe, unsafe pre-probe rejection, and post-filter `maxItems` capping.

## Evidence artifact

`test/e2e/beta2_startup_e2e_test.dart` writes
`test-results/e2e/<os>/beta2-startup-finding6-report.json` with schema
`dacx.e2e.beta2.v1`, following the existing audit report convention. IDs are
`B2S.1` through `B2S.7`.

## Non-goals

- No real network mounts, user preferences, or platform apps.
- No source-load coordinator or player-screen behavior changes.
- No new dependency or broad CLI API break.
