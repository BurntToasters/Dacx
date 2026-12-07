# Format registration failure inventory

Before changing format registration, the release tooling and packaging must reject
or prevent these failures. `scripts/format-registration.test.js` checks each one.

1. An extension in the playback sets (`PlayerPathUtils.audioExtensions`,
   `videoExtensions`, `M3uPlaylist.extensions`) is missing from the extension
   lists in `scripts/package-release.js`, from the `public.filename-extension`
   arrays in `macos/Runner/Info.plist`, or has no MIME type in the test table that
   is missing from either `.desktop` file `MimeType=` list.
2. `macos/Runner/Info.plist` does not pass `plutil -lint`.
3. The metainfo description or any other metainfo text still mentions deb or rpm.
4. The `MimeType=` lists of `linux/packaging/dacx.desktop` and
   `flatpak/run.rosie.dacx.desktop` differ as sets.
