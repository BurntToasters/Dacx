# GPG signer failure inventory

`scripts/gpg-sign.js` signs and uploads one platform's release artifacts per run. It must fail
safely for these cases:

1. No draft exists for the tag, so the signer creates a new release.
2. The draft for the tag is on page 2 of the release listing, so the signer does not find it.
3. The tag belongs to a published release, so assets are uploaded without `--allow-published`.
4. A stray archive such as `old.zip` under `build/` or `release/` is signed or uploaded.
5. An expected asset of the current platform is missing, so the run reports success with an incomplete release.
6. Another platform's primary asset under `build/` is signed or uploaded instead of being ignored.
7. An unknown `DACX_SIGN_PLATFORM` value falls back to another platform instead of failing.
