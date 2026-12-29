# Opening playlist files: failure modes

Written before the code, per AGENTS.md.

- M39.1 A `.m3u8` that is only a list of files, without `#EXTM3U`, does not open as a playlist.
- M39.2 The same text with URLs, saved as `.m3u8`, does not open as a playlist.
- M39.3 An HLS `.m3u8` with `#EXTM3U` and `#EXT-X-` tags is imported as a queue.
- M39.4 An HLS file with `#EXT-X-` tags but no `#EXTM3U` is imported as a queue.
- M39.5 An empty `.m3u8` no longer keeps its present open result and message.
- M39.6 A missing `.m3u8` says the playlist could not be imported.
- M39.7 An unreadable `.m3u8` says the playlist could not be imported.
- M39.8 A binary `.m3u8` is imported as a playlist.
- M39.9 A Windows-1252 playlist that names a file with a typographic apostrophe or dash cannot find that file.
- M39.10 Decoding playlist bytes throws, or maps a defined Windows-1252 byte in 0x80-0x9F as Latin-1, or changes one of the five undefined bytes.
- M39.11 Toggling shuffle while a playlist is opening discards the new queue.
- M39.12 A `.m3u8` with `#EXTM3U` and a plain file list no longer imports.

Run: `flutter test test/e2e/audit13_playlist_files_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-playlist-files-report.json`.
