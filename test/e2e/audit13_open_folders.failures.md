# Opening folders and drops: failure modes

Written before the code, per AGENTS.md.

- M38.1 Opening a folder queues `._` sidecar files, which then fail to play.
- M38.2 Opening a folder queues media under `.Trashes`, `.Trash`, `.Trash-*` or `$RECYCLE.BIN`.
- M38.3 Opening a trash folder itself leaves its media out.
- M38.4 A media file whose name starts with a dot other than `._` is left out.
- M38.5 Hidden sidecars and trash contents are counted as skipped files.
- M38.6 A folder that contains a plain-playlist `.m3u8` queues that file, which is then refused as an invalid path.
- M38.7 An HLS `.m3u8` inside a folder is left out of the queue.
- M38.8 Toggling shuffle while a dropped folder is opening discards the new queue.
- M38.9 A single folder path from the command line or Open With says the file was not found.
- M38.10 A UNC or otherwise unsafe folder path from that origin is opened, or is checked on disk before it is refused.
- M38.11 Dropping a folder with no media says the playlist is empty.
- M38.12 Dropping a second folder while the first is still being read shows a message for the replaced scan.
- M38.13 Dropping one missing file shows two messages.
- M38.14 A dropped folder cut at the queue limit says nothing about the files left out.
- M38.15 The empty-folder or truncation message is shown twice.

Run: `flutter test test/e2e/audit13_open_folders_e2e_test.dart`.
Report: `test-results/e2e/<os>/audit13-open-folders-report.json`.
