# libmpv resolver failure inventory

Enumerated before implementation, per `AGENTS.md`.

- Pin file missing, malformed, wrong version/release URL, or carrying a placeholder/invalid report digest.
- Report fetch fails, times out, redirects away from HTTPS, exceeds its size limit, or returns bytes whose SHA-256 differs from the pin.
- Report JSON is malformed, has the wrong version or commit shape, does not declare overall success, omits/adds a target, or has a target with the wrong identity/status/smoke/hash/archive path.
- The requested target is malformed or absent from the six-target report; duplicate overrides cause duplicate work.
- An implicit target selection fetches unrelated platform assets instead of using only the current host's documented target set.
- Offline mode lacks a cached report or archive, or either cached object is truncated, altered, or inconsistent with the pinned digests.
- An online run ignores a valid content-addressed report already cached for the current pin and needlessly requires network access.
- Asset fetch fails or yields bytes whose SHA-256 differs from the report; a failed attempt must not replace a valid cache object.
- Archive listing fails, is malformed, misclassifies `Attributes = D` directories, mishandles Windows separators, contains an absolute/traversal/drive-qualified path, link/special file, duplicate path, unexpected file, or omits a required payload.
- A real 7z produced from the builder's `packageInputs` plus its legal files cannot be listed, validated, extracted, or reused by the production 7z adapter.
- Extraction is attempted before the archive digest is verified, writes outside staging, emits symlinks/special files/unexpected paths, or leaves a missing/empty required library, header, Windows import library, or notices file.
- A reused extraction has missing, extra, non-regular, empty, or modified files, or its retained source report/receipt does not bind to the pinned report and archive.
- Cache publication fails partway through; a complete previously published content-addressed entry must remain usable and staging files must be cleaned up.
- CLI help must not read the pin or access the network; default and explicit targets must resolve exactly to expected target IDs.
- A fresh builder has 7-Zip installed but not on PATH: winget and the 7-Zip installer leave `7z.exe` only under `Program Files\7-Zip`, and a GUI/Xcode-launched build on macOS lacks the Homebrew `bin` directory. The resolver must probe those default install locations before failing.
- A fresh builder has no 7-Zip at all. The failure must name the per-OS install command, and `npm run setup:mac` / `setup:win` must install it so the first `get:libmpv` on a new VM succeeds; a failed or unavailable package manager must stop setup with the manual command rather than report success.
- A probed default location exists but is not a working 7-Zip (broken install, wrong architecture); it must be skipped, not selected.

## In-repo install model (`resources/libmpv/`, tracked `checksums.json`)

Enumerated before the rewire from the per-user cache to the ROSI `get:ffmpeg` model.

- `resources/libmpv/checksums.json` is missing, unparseable, has the wrong schema, or names a version/release tag/report digest that differs from `.libmpv`; the resolver must fail closed and name `npm run get:libmpv:update`, never install unverified files.
- The manifest lacks the requested target, lists an unknown target, a malformed digest, a wrong archive name or install path, or a file set that differs from the archive contract.
- Installed files are verified only against a local receipt instead of the tracked manifest, so a tampered tree with a rewritten receipt is accepted.
- An installed tree has a missing, extra, empty, linked, or modified file, or its retained report/receipt does not bind to the pin and manifest. Online runs must replace it from a verified download; `--check`/`--offline` must fail without network access or 7-Zip.
- A current, verified install triggers a download, a report fetch, or 7-Zip anyway, so builders with files in place cannot build offline.
- The published report's commit or archive digest disagrees with the tracked manifest (stale manifest or replaced release asset); nothing may be installed.
- An archive passes its SHA-256 but an extracted file differs from the manifest; nothing may be installed and the previous install must survive.
- Replacement fails midway (download, extraction, rename); the previous verified install must remain in place and staging/temp directories must be removed.
- Binaries or staging directories get committed: only `checksums.json` and `README.md` under `resources/libmpv/` may be tracked.
- `--all` or default target selection resolves to anything other than the six published targets / the host's documented set.
- `--force` leaves the old files when the refetch fails verification.

## Pin update flow (`npm run get:libmpv:update`)

- The update trusts a new report without showing its digest, or accepts a report whose version differs from the requested one, is unsuccessful, or lacks a target.
- Re-running for the already pinned version accepts a report that differs from `.libmpv`.
- Any of the six archives fails download, digest, listing, or extraction: `.libmpv`, `checksums.json`, and every installed target must be exactly as before.
- `.libmpv` and `checksums.json` are written non-atomically or disagree with each other or with the installed files after a successful update.
- A failure while swapping installs leaves a mix of old and new targets instead of rolling back.
- The printed diff omits a changed file hash, so a reviewer cannot cross-check before committing.
