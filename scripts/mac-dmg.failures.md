# macOS DMG compression (ULMO) failure inventory

Enumerated before switching `Dacx-macOS.dmg` from UDZO (zlib) to ULMO (LZMA),
as ROSI's `convert-dmg-ulmo.mjs` does. Dacx builds the image itself from a
stage folder, so it is created as ULMO directly in `scripts/package-release.js`
(unsigned/dev packaging) and `scripts/mac-codesign.sh` (signed release).
ULMO needs macOS 10.15; Dacx's deployment target is 15.0.

- `hdiutil create` succeeds but the image is not ULMO (older hdiutil, a reverted flag, or one of the two creation sites left on UDZO); packaging must read the format back with `hdiutil imageinfo` and fail on anything else.
- The image is damaged or unreadable; `hdiutil verify` must pass before the DMG is signed, notarized, or checksummed.
- The format check runs after signing or notarization, so a wrong image is submitted to Apple first.
- A failed creation leaves a previous `Dacx-macOS.dmg` in `release/` that later steps sign and upload; the old image is removed before creation and a failure stops the script.
- The DMG contents change with the format (missing `Dacx.app` or `Applications` link); the same stage folder is used, and the packaged-DMG playback smoke mounts the result.
- `npm run release:package:mac` runs after `release:mac:codesign` and replaces the notarized, stapled `Dacx-macOS.dmg` with an image holding an ad-hoc-signed app. A DMG that passes `xcrun stapler validate` must be kept (as the ZIP from mac-codesign.sh already is) unless unsigned QA is requested explicitly with an empty `APPLE_SIGNING_IDENTITY`.
