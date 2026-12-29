# Media files that point to other files: failure modes

Written before the code, per AGENTS.md. Some formats (mpv EDL, cue sheets,
`[Reference]`, `[InternetShortcut]`, HLS playlists) are text that names other
files. The engine recognizes them by content, whatever the file is called. On
Windows, a name like `\\server\share` makes the PC sign in to that server.

Blocked too little:

- M21.1 A text file named like a video opens the address written in it.
- M21.2 A local HLS playlist opens a network share: as segment, init segment, key, audio group or variant, with `\\`, `//` or `file:`.
- M21.3 A local HLS playlist names a harmless local file that is itself a playlist naming a share, also with a byte order mark or, for a variant, without a header.
- M21.4 An HLS playlist from the web opens files on this computer.
- M21.5 A local HLS playlist with web addresses names a web playlist that opens files on this computer.
- M21.6 A crafted subtitle file next to a harmless film is loaded with it and opens the address written in it.
- M21.7 A crafted file that the user adds as subtitle or audio track does the same.
- M21.8 The block is gone when the file repeats or is opened again.
- M21.9 The seek preview opens what the player refuses.

Blocked too much:

- M21.10 Plain media, embedded chapters, or a normal subtitle file next to the film no longer work.
- M21.11 MKV files with ordered chapters play in the wrong order or length.
- M21.12 Local HLS playlists with relative segments, keys and variants, or with web addresses, no longer play.
- M21.13 HLS from the web no longer plays.
- M21.16 A local HLS playlist is refused because of a web address in a tag that the engine never reads, such as ad or session data.
- M21.17 A plain text file next to the media, such as `film.txt` or `film.nfo`, takes the access away.

Other:

- M21.14 A playlist that names itself keeps the check running forever.
- M21.18 When a playlist is refused, the file before it keeps playing without any controls.
- M21.15 A media_kit update changes its engine options, and the copy in Dacx drops the change.

Known cost, accepted: cue sheets and mpv EDL files opened directly no longer
play. Dacx never listed them as supported. Local HLS playlists that mix local
files and web addresses are refused.

Run the rules: `flutter test test/e2e/audit13_media_references_e2e_test.dart`.
Run with the real engine: `integration_test/libmpv_contract_test.dart` (see `docs/QA.md`).
Reports: `test-results/e2e/<os>/audit13-media-references-report.json` and
`audit13-media-references-engine-report.json`.
