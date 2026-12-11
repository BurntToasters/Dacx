# Beta 2 preview/media audit failure modes

Written before the production edits, per AGENTS.md. Scope: seek-preview
request lifetime and serialization, the seek duration label's accessibility
value, and Linux MPRIS inbound-command gating. No live D-Bus session, media
player, user file or network access is used; the E2E suite uses the existing
seek-preview test seams, widget semantics, method-channel fakes and a focused
source-wiring assertion for the Linux adapter's post-probe enabled state.

## F-PM-1 seek preview request lifetime

Invariant: every `requestPreview` future completes exactly once. It resolves
with bytes belonging to the source generation that was current when the
request was issued, or `null` when that request was superseded, the source
changed, the preview was disabled, or the service was disposed. No capture or
cache write from an old source may complete or evict a newer pending request.

- PM1.1 A capture for source A is in flight when source B loads and the user
  requests the same quantized timestamp. `_runPending` remembers only the
  completer and key, compares only the key after the await, then clears the
  newer B pending completer and key. B's future can hang forever or receive A's
  frame. Test: B2-PM-1.1.
- PM1.2 The capture test seam inserts its bytes into the cache after the
  await without checking the source generation. A late A capture repopulates a
  cache that was cleared for B, so B's same-timestamp request is served A's
  frame and no B capture runs. Test: B2-PM-1.2.
- PM1.3 Teardown/disposal does not advance the source generation and does not
  complete the active request. A late capture can still insert bytes and the
  pending caller is never resolved. Test: B2-PM-1.3.
- PM1.4 Foreground capture and prefetch capture run at the same time because
  `_runPending` checks only `_busy` while `_drainPrefetch` can already be
  awaiting a seek/screenshot. Two operations then drive one hidden player.
  Test: B2-PM-1.4.
- PM1.5 Serializing the two paths must not starve foreground hover previews
  behind a prefetch capture, and prefetch must resume after the foreground
  request finishes. Test: B2-PM-1.4, B2-PM-1.5.
- PM1.6 Coalescing a newer hover key onto an in-flight request must still
  resolve the shared future with the newest requested frame; the existing
  audit6 coalescing contract is preserved. Covered by
  `test/e2e/audit6_behavior_regressions_e2e_test.dart`.

## F-PM-2 seek duration label semantics

Invariant: the label remains a button that toggles total/remaining time and
exposes the exact visible formatted duration as its semantic value. Excluding
the child text must not remove that value.

- PM2.1 `excludeSemantics: true` removes the `Text` node and no explicit
  `value` is supplied, so assistive technology hears only the toggle hint and
  never the current duration. Test: B2-PM-2.1.

## F-PM-3 Linux media-session disabled startup and live toggle

Invariant: when media-session integration is disabled, no inbound MPRIS or
native command reaches the `commands` stream. The MPRIS object may stay
registered so desktop controls look stable, but every inbound method is gated
at the adapter and again at the service. Re-enabling restores commands without
recreating the D-Bus object on the same run.

- PM3.1 `init(enabled: false)` constructs `_MprisAdapter` with its internal
  `_enabled` defaulting to `true`, so desktop play/pause/next commands work
  despite the setting being off. Test: B2-PM-3.3.
- PM3.2 `_MprisAdapter.onPlay`/`onPause`/`onPlayPause`/`onNext`/`onPrevious`/
  `onStop`/`onSeek`/`onSetPosition`/`onLoopStatus`/`onShuffle`/`onVolume`/
  `onPlaybackRate`/`onRaise`/`onQuit` do not inspect enabled state. Test:
  B2-PM-3.3.
- PM3.3 The service's `_dispatchCommand` does not gate by `_enabled`, so a
  native bridge command or an adapter bypass still reaches consumers after a
  live disable. Test: B2-PM-3.1, B2-PM-3.2.
- PM3.4 The MPRIS probe is asynchronous. If the user toggles the setting while
  `init` is awaiting the name probe, the adapter must be constructed with the
  current `_enabled` value, not the value captured at `init` entry. Test:
  B2-PM-3.4.
- PM3.5 Re-enabling must reopen both the adapter gate and the service gate
  without recreating the adapter, and disabling must not leave the gate open.
  Test: B2-PM-3.2, B2-PM-3.3.

## Evidence

The E2E writes
`test-results/e2e/<os>/beta2-preview-media-report.json` with schema
`dacx.e2e.beta2.preview-media.v1`, candidate version `1.1.0-beta.2`,
and the expected/passed/missing scenario ids plus `scenario_complete`.
