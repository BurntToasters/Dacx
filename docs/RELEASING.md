# Dacx Release Runbook

This runbook covers beta and stable releases for Windows x64, universal macOS,
and Linux x64. Keep release keys and `.env` files on dedicated release machines.

## Prepare a version

1. Set `package.json` version.
2. Run `npm run u`.

`npm run u` synchronizes package metadata and `CHANGELOG.md`. It updates only
download-table URLs, inserts one blank current-version heading, and switches the
beta notice. Add release notes after this command. The command is idempotent.

It also upgrades npm and Dart packages, but only to versions published at least
72 hours ago. `scripts/pub-safe-update.js` enforces this for Dart packages, and
`.npmrc` (`min-release-age=3`) enforces it for npm. To accept one younger Dart
version, for example an urgent security fix:

```text
npm run update:pub -- --allow-young package@version --reason "why"
```

`npm run check:release-notes` is stricter than `npm run u`: it rejects an empty
current section. Do not run release packaging until this check passes.

## Run release preparation

Run on a clean, dedicated release machine:

```text
npm run release:prepare
```

The command installs locked dependencies, fetches the pinned libmpv into
`resources/libmpv/` when it is missing (`npm run libmpv:ensure`; a first fetch
needs network access and 7-Zip, which `npm run setup:<win|mac|linux>` installs),
checks the version and notes, refreshes licenses, cleans release staging, and
runs the full test gate. Review generated
license output before packaging.

### Native playback contract — release gate

All Windows, macOS, and Linux package proof must show FFmpeg 9.0.2 and mpv
0.42.0 from the library loaded inside the candidate package. macOS may report the
provider's `-dirty` suffix, and release proof must verify both arm64 and x86_64
slices. The package probe also verifies the absolute loaded-library path, its
digest and size, a rendered PNG video frame, a one-second seek, and the active
fixture subtitle cue. The draft verifier rejects old package/playback schemas
and requires this evidence for each of the six formats. See
`docs/NATIVE_DEPENDENCIES.md` and `docs/QA.md` for provider staging and the
repeatable E2E workflow.

Build and sign on platform-specific machines:

```text
npm run release:win
npm run release:mac
npm run release:linux
```

The Windows machine creates the shared GitHub draft. macOS and Linux wait for the
same draft. Each machine uploads its artifacts and signatures; none publishes it.

If the draft targets a different commit than this checkout, the draft step stops.
To accept it anyway, append `-- --skip-check` (for example
`npm run release:mac -- --skip-check`). This sets `FORCE_UPLOAD=1` for the
draft, build, and upload steps only, not for `release:prepare`.

## Verify draft before publishing

Each platform signs and uploads only its own artifacts. On the verifying machine,
gather all six artifacts into `release/` first:

```text
gh release download <tag> --dir release
```

Create a passing package proof report for **every shipped format** under:

```text
test-results/release-proof/<version>/
```

Required matrix: Windows MSI; macOS DMG **and ZIP**; Linux AppImage, Flatpak,
and tar.gz (six artifacts total). DEB and RPM packages are retired from 1.1.0
onward; stale copies must not be signed, hashed, uploaded, or mirrored. Reports
use `dacx.e2e.package.v3`, contain the candidate version and platform,
`status: "passed"` and `releaseProof: true`, and bind artifact name/hash to
local candidate bytes. Their nested `desktop-playback.v2` evidence must bind
the loaded pinned library, exact FFmpeg/mpv versions, rendered frame, seek, and
active fixture subtitle. Use distinct report names per format. Playback
receipts may coexist in the directory; they are not package proof. See
`docs/QA.md` for commands, including Flatpak candidate-commit binding. Remote
DEB/RPM assets fail the verifier's exact asset-set check.
Then run:

```text
npm run release:verify-draft
```

The verifier checks the exact primary asset matrix, checksum contents, detached
GPG signatures from the pinned `GPG_FINGERPRINT`, the pinned repository Ed25519
Windows update keys, live GitHub draft asset bytes/digests, and all six package
proof reports. It writes
`test-results/release-proof/<version>/report.json` plus `report.json.log` and
never publishes a release.

Release window-mode geometry proof on real macOS/Linux desktops must run
`integration_test/window_modes_e2e_test.dart` with `DACX_E2E_HARD_GEOMETRY=1`
(see `docs/QA.md`). Advisory headless CI geometry checks are not a substitute;
the strict flag is not a default headless-CI requirement. The Linux timeout
cause remains unresolved pending CI rerun and phase-receipt/log review.

Set `GPG_FINGERPRINT` (or `RELEASE_GPG_FINGERPRINT`) to the full primary-key
fingerprint in `.env`, or supply `--gpg-fingerprint <full-fingerprint>`.
The CLI value overrides the environment pin and does not require an environment
value. The verifier requires a matching GnuPG `VALIDSIG`
record for every primary artifact and checksum sidecar; signing subkeys are
accepted only when their primary fingerprint matches the configured pin.

Requesting either `--remote` or `--verify-signatures` selects publication mode:
exit code 0 requires `releaseProof: true` and **all** publication checks passing,
not just the requested subset. Use explicit `--inspect` for diagnostic/offline
runs, including remote fixtures or skipped GPG. Without either publication flag,
local-only runs also remain inspection.

Inspection can return exit code 0 and `status: "passed"` while having
`mode: "inspection"` and `releaseProof: false`. That is **not**
publication authorization. Unrequested/skipped GPG checks, `--no-remote`,
`--remote-assets-file` offline inventories, or a manifest verified only with an
alternate `--manifest-public-key` cannot establish publication proof.
`--inspect` never grants publication proof, even when every requested check passes.
A skipped check permitted by `--allow-gpg-skip` is inspection only.
`publicationBlockers` explains missing publication checks.

Publish manually only when `mode: "publication"`, `status: "passed"` and
`releaseProof: true`, all six native playback proofs pass, and the manual
checklist in `docs/QA.md` is complete. Keep the draft while fixing failures; do not replace
assets on a published release unless the maintainer explicitly approves it.

## Release sequence

- `beta.1`: feature-complete candidate.
- `beta.2`: regression and packaging fixes only.
- Additional beta: only for a remaining release blocker; prefer fewer than four.
- `1.1.0`: publish after the final beta passes Windows, macOS, and Linux E2E,
  packaged smoke, updater, signing, and draft-verifier gates.

Do not advertise an opt-in feature as stable until all six shipped artifact
formats have passing proof reports. Keep the default app path minimalist.

## Recovery

If a candidate fails, leave the GitHub release as a draft, fix the branch, rerun
`npm run u` if the version changed, and repeat all affected platform checks.
Record failed reports and command logs with the candidate. For a published issue,
follow the maintainer's rollback or replacement decision; never delete release
assets as an unreviewed workaround.
