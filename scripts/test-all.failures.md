# Flutter Test Output Detection Failure Inventory

`node scripts/test-all.js` decides whether `flutter test` passed from its exit
code and output. It must not misreport either way in these cases:

- A passing run logs "failed to load" (any case) from app, plugin, image or
  native-library code, and the run is reported as failed.
- A passing run includes a test name or log line containing "some tests
  failed", and the run is reported as failed.
- A passing progress line carries a stale negative count without `[E]`, and the
  run is reported as failed.
- Windows CRLF output hides the summary or failure markers.
- A real load failure (`Failed to load "<path>":`) is ignored because the
  process exited 0.
- A real failed test line (`-N: ... [E]`) is ignored.
- The final summary reports `-N` or `Some tests failed.` and the run is
  reported as passed.
- "All tests passed!" appears only inside a log line, not as the final summary,
  and the run is reported as passed.
- The output stops before Flutter prints a final summary, and the run is
  reported as passed.

# Gate Status Failure Inventory

`node scripts/test-all.js` must not report a non-failing step as PASS, and must
not let lint or a SKIP/ADVISORY step change the exit code. It must not misreport
in these cases:

- A build smoke that skipped (`BUILD_SMOKE_SKIPPED:` marker, exit 0) is shown as PASS.
- `outdated` or `cacert` is shown as PASS instead of ADVISORY.
- A failing `npm run lint` does not fail `test:all`.
- A SKIP or ADVISORY step fails the run, or a real failure is counted as SKIP or ADVISORY.

# Pinned Reporter Failure Inventory

Regression cases must exist before changing the gate.

- A GitHub reporter success is rejected despite a zero process exit.
- A compact success with skipped tests is rejected.
- A reporter failure, load failure, or nonzero exit is accepted.
- An all-skipped run or a truncated run is accepted as full proof.
- A success phrase inside an application log is mistaken for a closing summary.
- Final counts are taken from an earlier progress line or failure summary.

Run `node --test --test-reporter=tap scripts/test-all.test.js` in the isolated
runner. Retain the reporter output, exit code, and source hashes as evidence.
