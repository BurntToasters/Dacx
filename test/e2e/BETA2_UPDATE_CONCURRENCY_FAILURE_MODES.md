# Beta.2 finding 5 — Windows self-update concurrency failure inventory

Baseline: `4f04c75cc9d4d9785b1ab018edd9bc03d01d1ae5`

Audited candidate: `1.1.0-beta.2`. The E2E fixture's synthetic release target is
`0.10.0`; it is fixture data, not the audited candidate version.

## Bug

`SelfUpdateService._installInFlight` is instance-local. Every dialog/window
constructs a new `SelfUpdateService`, so two attempts in one process both pass
the guard. Across processes there is no guard at all.

`_cleanUpdateCache()` deletes every `.msi`/`.zip`/`.ps1`/`.vbs` file directly in
the update directory, and the downloaded MSI uses the fixed name
`Dacx-Windows-x64.msi`. A second attempt can therefore delete the first
attempt's verified MSI before the helper installs it, or overwrite it while the
first process is verifying/handing off. The staged helper also used a fixed
path (`updates/dacx-update-helper.exe`), so two attempts could race on the copy.

## Required decision

Acquire an OS-enforced lease in the update directory **before** any Windows
cache cleanup, download, or helper staging. A second instance/process fails
closed as already-in-progress without deleting or mutating live artifacts, the
pending marker, or invoking the helper. POSIX advisory locks are per process,
so a same-process ownership guard is also required.

## Invariants

1. No signature, manifest, checksum, Authenticode, allowlist, or host trust
   behavior is weakened.
2. No installer, msiexec, PowerShell bootstrap, or real network call runs in
   tests. Every download/fetch/verify/spawn seam is injected.
3. Cancellation, progress callbacks, failed-attempt cleanup, and all existing
   injection hooks keep working.
4. The lock file name is stable and the lock file is never deleted on release.
5. Lease ownership is decided by the OS lock plus the same-process guard,
   never by a PID file or by a timestamp inside a lock file.
6. A spawned attempt keeps its verified MSI in a private per-attempt directory
   until the helper owns installation. A handoff marker written before spawn
   makes that directory permanently ineligible for sweep-by-age.
7. The pending marker is written only by an attempt that actually spawned.
   A rejected/failed/cancelled orchestration path neither overwrites nor clears
   a foreign marker.

## Exhaustive failure inventory

| ID | Failure mode | Required behavior | Test |
| --- | --- | --- | --- |
| F1 | Two `SelfUpdateService` objects in one process start at once (POSIX would grant both advisory locks). | Static in-process ownership set rejects the second before it opens/locks the file. | C1, C7 |
| F2 | Two processes start at once. | Second process' non-blocking OS lock acquisition fails closed as already-in-progress. | C4 |
| F3 | Second attempt deletes the first attempt's MSI via `_cleanUpdateCache`. | Rejection happens before cleanup; verified MSI is in a unique per-attempt directory. | C1, C4, C6 |
| F4 | Second attempt overwrites the fixed-name MSI. | Downloads and helper staging use a unique private per-attempt directory. | C1, C6 |
| F5 | Second attempt reuses/overwrites the staged helper. | Helper is staged inside the attempt directory; `stagedWindowsUpdateHelperPath` contract is unchanged. | C1, C6 |
| F6 | First attempt fails or is cancelled while holding the lease. | Lease is released in `finally`, partial attempt directory is deleted, retry succeeds. | C2, C3 |
| F7 | First process crashes while holding the lease. | Kernel releases the lock on process death; no stale PID logic; retry succeeds. | C5 |
| F8 | Lock file is deleted on release, letting a second process lock a new inode. | Stable lock file is kept forever; only the OS lock is released. | C7 |
| F9 | Rejection happens after cleanup starts. | Lease is acquired before `_cleanUpdateCache`; legacy artifacts are untouched by the rejected attempt. | C4 |
| F10 | Successful spawn's MSI is swept by a later attempt before the helper installs. | Handoff marker written before spawn; cleanup skips marked directories regardless of age. | C6 |
| F11 | Pre-handoff crash leftovers accumulate without bound. | While holding the lease, attempt directories without a handoff marker and older than 24 h are swept. Delete failures are tolerated. | C6 |
| F12 | Rejected concurrent request overwrites/clears the pending marker. | Service rejects before marker IO; orchestration writes the marker only after a spawned result. | C8, C9, C10 |
| F13 | Cancellation regresses or progress stops. | Cancel token still created before the lease; progress hook still passed to the transfer; cancellation releases the lease and cleans the attempt. | C3 |
| F14 | Test hook `applyWindowsUpdate` bypasses coordination. | Hook calls `_applyWindows` → `_applyWindowsGuarded`, which always acquires the lease. | C1–C11 |
| F15 | Large/blocking lock wait makes the UI hang. | Acquisition is non-blocking; contention is an immediate deterministic failure. | C4 |
| F16 | Clock jump or long update makes a live handoff directory look stale. | Epoch-based age is ignored when the handoff marker exists; no path deletes helper-owned data. | C6 |
| F17 | Orchestration writes the pending marker for a non-spawned outcome. | `triggerUpdateAction` writes only on `spawned`, immediately before the injected/default exit. | C9 |
| F18 | Orchestration clears or overwrites a foreign marker on failed/cancelled/rejected outcome. | Failed and cancelled outcomes perform no marker write or clear. | C10 |
| F19 | Spawn bootstrap times out after the handoff marker was written, so a helper may be live. | Never delete a handoff-marked attempt directory; release the lease and allow retry without touching it. | C11 |
| F20 | Spawn definitively fails (`launched == false` or non-zero bootstrap exit) before helper ownership. | Clear the handoff marker and delete only this attempt directory. | C11 |

## Boundedness

- Lock acquisition is a single non-blocking `FileLock.exclusive` call. No retry
  loop, no timeout to tune, no PID polling.
- Lock lifetime is the OS file-handle lifetime. Process exit or crash releases
  it; the stable lock file remains.
- Same-process ownership is a synchronous set insertion keyed by the absolute
  lock path, before any `await`.
- Failed/cancelled attempts delete only their own directory. Legacy fixed-name
  artifacts are deleted immediately (new live attempts never use them).
- Pre-handoff crash leftovers are swept only when older than 24 h, while the
  sweep holds the lease.
- Handoff-marked directories are never swept by age. A helper completion signal
  would require helper changes (out of scope); the accepted cost is one
  retained attempt directory per successful spawn (and per unknown spawn
  outcome), never deletion of live helper data.
- Rejected attempts return `spawnFailed` with
  `An update is already in progress.` and perform no cleanup, download,
  marker, or helper IO. They only open the already-owned directory lease and
  close it again.

## Handoff design

A successful attempt keeps
`updates/attempt-<epochMs>-<random>/Dacx-Windows-x64.msi` and
`updates/attempt-<epochMs>-<random>/dacx-update-helper.exe`. Immediately before
spawning the helper (after all verification and helper staging), the service
writes `update_handoff.json` in the attempt directory. If the marker cannot be
written, the attempt fails before the helper is spawned. If spawn succeeds, the
directory is retained. A definitive spawn failure clears the marker and
deletes only this attempt; an unknown spawn outcome retains it.

`_cleanUpdateCache` skips every attempt directory containing the handoff
marker, even if its epoch name is older than the sweep threshold. Only
directories that never reached handoff can be reclaimed.

Since 1.1.1, the start of Dacx also removes a marked directory when the running
version is that update's version or a later one. See
`audit13_update_leftovers.failures.md`.

The failure cleanup path uses the same rule: a marked directory is never
deleted. A definitive spawn failure (`launched == false` or a non-zero
bootstrap exit) proves no helper was created, so the service clears the marker
and deletes only its own attempt directory. A bootstrap timeout or thrown spawn
call leaves the outcome unknown; the marker stays and the directory is
retained. The helper command receives the MSI path explicitly and
`--exe <dacx.exe>`; the helper log remains `updates/helper.log`. No lock
ownership is transferred to or required from the helper.

## Pending marker coordination

`triggerUpdateAction` previously wrote `update_pending.json` before opening the
dialog and cleared it after any non-spawned result. A rejected concurrent
request could therefore overwrite the active attempt's marker and then delete
it. The narrow fix writes the marker only after a spawned result, immediately
before exit, and never clears it on failure/cancel. `UpdatePendingMarker` itself
is unchanged.

Test-only seams in `triggerUpdateAction` inject the service factory, the
platform-support decision, and the final exit sequence. When the exit seam is
provided, the marker is written and then the seam runs instead of
`AppExitHooks.runAll()` + `exit(0)`; production defaults are unchanged. C9
covers the spawned-write case; C10 covers failed/cancelled preservation of a
pre-existing foreign marker.

## Report

`test-results/e2e/<os>/beta2-update-concurrency-report.json` records the
audited candidate version (`1.1.0-beta.2`) separately from the fixture target
(`0.10.0`), per-scenario status derived from the expected ID set, and an overall
`status`/`complete` that is `passed`/true only when every expected scenario
passes.

## Out of scope

- Cross-version races with an old binary that does not know about the lease.
- Any change to Windows helper C++ code, MSI payloads, signing, or manifests.
- Reclaiming completed handoff directories (needs a helper completion signal).
- Real installer execution, elevation, network access, or certificate data.
