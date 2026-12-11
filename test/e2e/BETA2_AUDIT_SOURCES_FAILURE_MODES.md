# Beta 2 audit: sources, queue intent, bookmarks and screenshots

Written before the production changes, per AGENTS.md. Scope is the beta.2
source/queue lane only:

- `SourceLoadCoordinator.enqueueSources` replace-and-play intent.
- `SourceLoadCoordinator.resolveBookmarkScope` covering-folder rebasing.
- `PlayerScreenshotAction` custom-directory validation inside a scope.
- `PlaylistService.removeMissingFiles` sandbox-aware existence checks.

No live security scopes, user files or native services are used. The bookmark
channel is mocked with deterministic tokens, and all files live in a temporary
directory.

## Invariants

- A replace-and-play batch is a single queue intent captured when the user
  requests it. A user clear, reorder, append or stop while the batch is opening
  wins: no stale candidate retry runs and no stale replace commits.
- Replace-and-play intents are monotonic. When a newer replacement is
  requested, an older queued or in-flight replacement must not commit after it,
  even if both captured the same queue revision. The newest replacement wins
  unless a clear, reorder, append or stop happens after it.
- Playlist revision and edit intent are separate. Internal source-coordinator
  writes (predecessor `setPlayingSource`, rollback/restore, queue advance, and
  replacement commits) update the queue revision but not the edit revision.
  External queue mutations, including mutations made by synchronous listeners,
  still advance the edit revision.
- When a successful replacement candidate is opened but its commit is canceled
  by an external queue edit, and no newer replacement/load/stop intent is
  pending, playback is reconciled to the retained queue's current source inside
  the same serialized load transaction. This keeps the highlight, Next/Previous
  and actual playback coherent while preserving the user's latest queue choice.
  If the retained queue has no current source, the same transaction stops and
  resets the media surface instead of leaving the candidate playing.
- If the retained current source cannot be loaded, reconciliation rechecks that
  no newer replacement/load/stop intent appeared and then stops/resets inside
  the same transaction. A canceled candidate must never remain playing outside
  the retained queue.
- A failed exact screenshot bookmark resolution must not delete the configured
  destination grant. Repeated screenshot attempts keep reporting the directory
  failure instead of falling back to Pictures.
- Rebasing preserves macOS literal backslashes in POSIX filenames. Covering
  matching still uses the existing normalized comparison, but a file named
  `AC\DC.mp4` is not rewritten as `AC/DC.mp4`.
- A successful open with no intervening user intent still replaces the queue,
  starts at the opened candidate, and reports truncation exactly as before.
- A failed open with no intervening intent still commits the attempted batch
  and its start index; a fully failed batch leaves the previous queue intact.
- A bookmark that covers a requested descendant must resolve the descendant
  under the bookmark's resolved root, never under the requested textual path.
  Rebasing only accepts a plain relative suffix: empty, `.` and `..` segments
  are refused.
- Screenshot directory existence is checked after the bookmark scope resolves,
  not before. A custom folder that has a bookmark never silently falls back to
  the default pictures folder; it either saves in the configured scope or
  reports `directoryUnavailable`. A configured folder without a bookmark keeps
  the established audit 9 fallback (M15.4) so a stale legacy path does not
  create folders.
- Every temporary scope started for a probe, save or resolution is stopped.
  Tokens never leave the coordinator/saver boundary.
- `removeMissingFiles` keeps its queue-edit semantics: it re-reads the live
  queue after the existence await and only removes paths found missing from
  the checked snapshot. A caller-supplied check can keep entries that a plain
  `PathProbe` cannot see because macOS denies the raw stat.

## Failure modes

- S1 The user clears the queue while the first candidate opens. The batch
  commits afterwards and resurrects the cleared queue with the old batch.
  Test: B2-S1.
- S2 The user reorders or appends while a candidate opens or while a failed
  candidate is being retried. The batch replaces the edited queue and keeps
  retrying candidates the user no longer asked for. Test: B2-S2.
- S3 Stop is requested while a candidate opens. The open completes and the
  batch replaces the stopped queue. Test: B2-S3.
- S4 A normal multi-file open no longer replaces the queue or starts at the
  opened candidate because the intent guard is too broad. Test: B2-S5.
- S5 Failed candidates lose their queued positions/start index, or a fully
  failed batch wipes the previous queue. Test: B2-S6, B2-S14.
- S6 A folder bookmark covers `/old/sub/clip.mp4` and resolves to `/new`.
  The resolver returns `/old/sub/clip.mp4`, outside the active scope, instead
  of `/new/sub/clip.mp4`. Test: B2-S7.
- S7 A traversal suffix (`/old/../escape/clip.mp4`) is rebased into the
  resolved root even though the suffix is not a safe descendant. Test: B2-S8.
- S8 The screenshot action checks the raw configured folder before resolving
  its bookmark, so a sandbox-denied custom folder falls back to the default
  pictures folder. Test: B2-S9.
- S9 A bookmarked custom folder that no longer resolves falls back to the
  default pictures folder instead of reporting a directory failure. Test:
  B2-S10.
- S10 A plain configured folder that does not exist no longer follows the
  established fallback (audit 9 M15.4), or the default save path regresses.
  Test: B2-S11.
- S11 `removeMissingFiles` uses `PathProbe` only, so a sandbox-denied but
  bookmarked queue item is removed. A caller-supplied predicate cannot fix it
  without breaking concurrent queue edits. Test: B2-S12, B2-S13.
- S12 The coordinator supplies a bookmark-aware check that leaks tokens,
  changes standalone `PlaylistService` behavior, or drops queue edits made
  while the existence check runs. Test: B2-S13.
- S13 Two rapid replace-and-play requests capture the same queue revision. The
  older batch commits first, then the newer batch sees the revision change and
  cancels itself, so the older replacement wins. The same happens when the
  newer request arrives while the older open is in flight. Test: B2-S15,
  B2-S16.
- S14 A predecessor `loadSource` synchronizes or restores the queue, or a
  predecessor advance runs, between a newer replacement's request and its
  commit. Those internal revision bumps cancel the newer replacement even
  though the user made no queue edit. Test: B2-S17, B2-S18, B2-S19.
- S15 An append or reorder during a successful replacement candidate cancels
  the commit but leaves the candidate playing outside the retained queue, so
  the highlight and Next point at another source. Test: B2-S20.
- S16 A failed exact screenshot bookmark lookup deletes the configured grant.
  The first click reports a directory failure but the second click falls back
  to Pictures. Test: B2-S10.
- S17 A real POSIX filename containing backslashes (`AC\DC.mp4`) is normalized
  into a subdirectory (`AC/DC.mp4`) while rebasing, so the wrong path is opened.
  Test: B2-S21.
- S18 A retained-null queue state (for example Stop leaves the old queue but
  clears the player's current source), then a replacement candidate is opened
  and the user clears the queue before commit. The UI sees no current file and
  does not stop, the candidate commit is canceled, and the retained current
  source is null, so the candidate is left playing outside the empty queue.
  Test: B2-S1.
- S19 Reconciliation finds a retained current source whose file is missing.
  The load returns false before switching playback, leaving the canceled
  candidate playing. Reconciliation must recheck intent and stop/reset instead.
  Test: B2-S22.

## Evidence

The E2E writes `test-results/e2e/<os>/beta2-sources-report.json` with schema
`dacx.e2e.beta2.sources.v1`, expected/passed/missing scenario ids (`B2-S1`
through `B2-S22`) and status.
