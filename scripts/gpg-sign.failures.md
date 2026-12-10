# GPG signer failure inventory

`scripts/gpg-sign.js` signs and uploads one platform's release artifacts per run. It must fail
safely for these cases:

1. No draft exists for the tag, so the signer creates a new release.
2. The draft for the tag is on page 2 of the release listing, so the signer does not find it.
3. The tag belongs to a published release, so assets are uploaded without `--allow-published`.
4. A stray archive such as `old.zip` under `build/` or `release/` is signed or uploaded.
5. An expected asset of the current platform is missing, so the run reports success with an incomplete release.
6. Another platform's primary asset in `release/` is signed, uploaded, or deleted instead of being ignored and preserved.
7. An unknown `DACX_SIGN_PLATFORM` value falls back to another platform instead of failing.
8. An unrelated or newer installer or disk image in `release/` (for example `Something-2.0.0.msi` or `Something-2.0.0.dmg`) is renamed to a canonical Dacx name and signed or uploaded.
9. A missing expected canonical asset is satisfied by an arbitrary same-extension file in `release/` or `build/`, so the run succeeds with the wrong bytes.
10. A duplicate or stale artifact under `build/` wins selection by mtime over the canonical packaged payload in `release/`, so the wrong bytes are checksummed, signed, and uploaded.
11. Checksums or signatures describe a payload other than the canonical `release/` asset selected for this platform.
