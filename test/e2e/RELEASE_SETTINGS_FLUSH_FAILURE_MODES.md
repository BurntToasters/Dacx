# Release settings flush failure modes

Write these regressions before changing `SettingsService`. Exercise public setters,
the real `SharedPreferences` cache/platform boundary, debounce timers, exit hooks,
and reopening persisted settings. Only the platform's completion is controlled.

| ID | Failure | Required proof |
| --- | --- | --- |
| F1 | Timer-started writes disappear from the pending map before completion. | Awaited quit stays pending until every platform write completes; reopening restores double/int/string settings. |
| F2 | A newer flush overlaps an older batch and the old value lands last. | Concurrent flush callers join one serialized drain; latest coalesced value is persisted last. |
| F3 | A setting changes while an explicit flush is awaiting its first batch. | The original flush drains the newer write without another flush or debounce delay. |
| F4 | A rejected platform write poisons the drain or strands later changes. | Existing best-effort error handling remains; a newer queued value and subsequent flush still complete. |
| F5 | An idle flush adds writes or repeated flushes resave unchanged resume state. | No-op flush remains write-free and the 800 ms debounce still holds. |
| F6 | A resume debounce timer starts a save, clears its timer, and quit skips it. | Quit joins the active save and reopening restores the position. |
| F7 | Resume saves overlap or a removal queued during a save is lost. | The original flush serializes and drains the latest cache, including deletion. |
| F8 | Settings finish first but change while quit is still awaiting resume persistence. | Quit drains settings queued while either persistence lane is active. |

Repeat:

```sh
flutter test --no-pub test/e2e/release_settings_flush_e2e_test.dart
```

Artifact: `test-results/e2e/<os>/audit9-release-settings-flush-report.json`
(override its directory with `DACX_E2E_REPORT_DIR`).
The report lists expected, passed, and missing IDs and fails closed.

Out of scope: retries/durability guarantees after platform failure, exit-hook
timeouts, immediate (non-deferred) setters, migration writes, cross-process
coordination, and reset/clear races with already-started persistence.
