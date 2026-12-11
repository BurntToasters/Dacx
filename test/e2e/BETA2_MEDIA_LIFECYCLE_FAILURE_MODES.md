# Beta 2 media lifecycle failure modes

Written before the code, per AGENTS.md. Scope: beta.2 audit findings 7
(queued bookmarks) and 8 (stale metadata). No live security scopes, user
files or external services are used; channels, players and time are
deterministic fakes.

## F7 queued bookmarks

The invariant is: a persisted bookmark that covers a live queue item or a
pending batch candidate survives every Recents/screenshot prune until neither
the queue nor a pending batch references it. Once the queue changes, is
cleared or disposed, or a pending batch fails, the extra retention is released
and the normal Recents/screenshot policy applies again.

- F7.1 First successful load of a multi-file pick/open prunes every later
  candidate's exact bookmark through `addRecentFile`, so next/previous cannot
  resolve later files. Test: B2-7.1, B2-7.2.
- F7.2 A prune fires during the first successful load, before
  `playlist.replaceSources` commits the batch, so only the loaded file is
  known. Test: B2-7.2.
- F7.3 A folder bookmark covers picked descendants; after the first file is
  recorded as recent, the folder key is pruned even though later items are
  queued. Test: B2-7.3.
- F7.4 `clearRecentFiles` while a queue is active drops bookmarks still needed
  by queued items. Test: B2-7.4.
- F7.5 Removing the last queued item covered by a bookmark keeps the bookmark
  forever (or clears a still-needed one). Test: B2-7.5, B2-7.3.
- F7.6 A batch whose candidates all fail to open leaves its bookmarks behind
  permanently. Test: B2-7.6.
- F7.7 Disposing or cancelling a pending batch resurrects/prunes bookmarks
  from a late load callback, or keeps them forever. Test: B2-7.7.
- F7.8 A broad fix retains every bookmark permanently or weakens URL/UNC
  path policy; the unrelated bookmark must still be pruned. Test: B2-7.1.
- F7.9 Opening a single file B from file A starts retention with the old queue
  only; B's bookmark, captured at picker time after A is already loaded, is
  pruned before `setPlayingSource` queues it, so B cannot reopen with its
  security scope. The test seeds B's bookmark immediately before that open,
  matching native picker timing on every platform. Test: B2-7.8.
- F7.10 A single load that replaces a queue with a failing file is pruned
  while the queue is temporarily short; restoring the queue leaves its
  bookmarks gone. Test: B2-7.9.
- F7.11 A disposed load queue returns without running the queued callback, so
  the pending retention token is never released even though nothing is
  queued. Test: B2-7.10.

## F8 stale metadata

The invariant is: `refreshMetadata` without `gen` binds to the load generation
and source that were current when it started. After every await (tag reads,
album-art export) it must re-check disposal, generation and source before any
UI or session write. Untagged display titles keep the extensionless on-screen
form and the media session keeps the file name.

- F8.1 `onDuration` starts a metadata refresh with no generation, a newer load
  completes first, and the old title/artist/album reaches the session. Test:
  B2-8.2.
- F8.2 Stop begins a new generation with no source; the old metadata still
  reaches the UI or session. Test: B2-8.3.
- F8.3 Disposal during the metadata await still writes UI/session state. Test:
  B2-8.4.
- F8.4 Album-art export is delayed, the user advances to another source, and
  the old title/art is pushed afterwards. Test: B2-8.5.
- F8.5 The fix breaks the normal tagged/untagged conventions: tagged title,
  artist and album missing; untagged on-screen title keeps the extension; or
  the media-session title loses the extension. Test: B2-8.1.

## Evidence

The E2E writes `test-results/e2e/<os>/beta2-media-lifecycle-report.json` with
schema `dacx.e2e.beta2.media-lifecycle.v1`, version candidate
`1.1.0-beta.2`, expected/passed/missing scenario ids and `scenario_complete`.
