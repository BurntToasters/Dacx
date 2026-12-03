# Audit 10 engine and queue regression failure modes

Tests are written and run before implementation. These use the complete player
screen with the headless engine and emit repeatable Audit10 JSON artifacts.

## Queue advancement

- All remaining opens fail: restore the original items and selected index.
- Backward exhaustion must restore selection too.
- Shuffle exhaustion must restore order and cursor, not only the selected item.
- A user append, removal, replacement, reorder, selection or shuffle change
  during an awaited open must not be overwritten by rollback or later skips.
- Revision changes that return to the same contents still count as user edits.
- A successful skip keeps its new selection; wrapping still attempts one lap.

## Engine probes

- A recoverable error must not suppress a later fatal error in the same load.
- Errors arriving during settling or an outstanding idle read coalesce.
- A fatal burst invokes recovery only once.
- A stale idle read cannot act on a newer source or clear its pending probe.
- An old generation's near-end classification must not leak into a new probe.
- Nonfatal probes rearm only themselves; they cannot cancel newer timers.
- Existing normal-end, stop, no-source and buffering behavior stays unchanged.

## Repeatable verification

`fvm flutter test test/e2e/audit10_engine_e2e_test.dart test/e2e/audit10_queue_skip_e2e_test.dart --reporter expanded`

Artifacts: `test-results/e2e/macos/audit10-engine-report.json` and
`test-results/e2e/macos/audit10-queue-skip-report.json`.
