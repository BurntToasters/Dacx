# Audit 10 E2E failure inventory

Each mode id `M<finding>.<k>` below maps to a test in one of the
`test/e2e/audit10_*_e2e_test.dart` files. Each test file writes a JSON report
via `test/support/audit10_report.dart` (`Audit10Report`, a subclass of
`Audit9Report`), and the report lists every mode id that passed. Report files
are written to `test-results/e2e/<os>/audit10-<area>-report.json` with schema
`dacx.e2e.audit10.v1`. The regression tests must fail if the corresponding lib
fix is reverted.

The modes that need a real engine (M1.10, M16.5, M16.6) live in
`integration_test/libmpv_contract_test.dart` and run against libmpv, not in
the headless E2E suite. They write `audit10-engine-real-report.json`.

## Finding 1: engine errors (area `engine`)

- M1.1 `engineErrorStream` does not carry media_kit error text; a headless `emitEngineError` is not delivered.
- M1.2 An engine error while `idle-active` is `no` shows a message or changes the loaded source (it must only be logged).
- M1.3 An engine error followed by `idle-active` = `yes` for the current load leaves the source shown as loaded with no message.
- M1.4 A burst of engine errors for one load shows more than one message.
- M1.5 An engine error from an earlier load clears or skips a newer source.
- M1.6 An engine error during a user stop, or with no current source, shows a message.
- M1.7 A failed URL shows the file wording instead of the stream wording.
- M1.8 In a queue-driven loop mode with a later playable item, an engine failure does not advance.
- M1.9 With loop-all and every item failing in the engine, the player cycles forever instead of stopping after one lap.
- M1.10 Real libmpv: a non-media file with a media extension emits no engine error or does not end with `idle-active` = `yes`.
- M1.11 An engine error followed by `completed` for the same load shows a failure message, or stops or advances a second time.
- M1.12 An engine error that arrives within 1.5 s of the end of a file with a known duration shows a failure message or stops playback.
- M1.13 The near-end guard hides a real failure: an idle engine after an error far from the end of a file with a known duration no longer shows the message.
- M1.14 The near-end guard hides a dropped stream: an idle engine after an error on a URL with no known duration no longer shows the stream message.

## Finding 2: queue skip (area `queue-skip`)

- M2.1 Advancing onto a missing file stops instead of loading the next playable item.
- M2.2 Skipping several items shows one message per item instead of one summary.
- M2.3 Previous skips forward instead of continuing backwards.
- M2.4 Without wrap the skip runs past the queue end or wraps; with wrap and nothing playable it loops more than one lap.
- M2.5 After a skip, `playlist.index` is not the item that is playing.
- M2.6 A successful first attempt shows an extra message or changes the index differently from before.

## Finding 3: multiple CLI files (area `launch`)

- M3.1 `CliArgsPolicy.parse` returns only the first valid argument, or changes the order.
- M3.2 Options, the new-instance flag or blank arguments are returned as paths.
- M3.3 A missing file is returned, or a supported http or https URL is dropped.
- M3.4 More than `PlaylistService.maxQueueItems` entries are returned.
- M3.5 With a first file and extras, the first is not opened first or the extras are not queued after it in order.
- M3.6 Extra relative paths are not resolved against the working directory, or URLs are rewritten.
- M3.7 A single-file launch behaves differently (the CLI inventory must still pass).

## Finding 4: colon in a path (area `launch`)

- M4.1 On macOS or Linux an existing file named `Show: Ep 1.mp3` is dropped.
- M4.2 `lavfi://sine` or `smb://host/a.mp3` is accepted on any platform.
- M4.3 On Windows `foo:bar.mp3` is accepted, or `C:\a.mp3` is rejected.
- M4.4 Quoted arguments or `file:` URIs are handled differently from before.
- M4.5 A relative colon path reaches the player without being made absolute.

## Finding 5: More menu (area `menu`)

- M5.1 One real audio track plus `auto` and `no` shows Audio track.
- M5.2 No real subtitle track shows Subtitle track.
- M5.3 Two real audio tracks hide Audio track, or one real subtitle hides Subtitle track.
- M5.4 Null tracks throw or show either entry.

## Finding 6: queue focus (area `queue-drawer`)

- M6.1 A focused row draws no outline, or an unfocused row draws one.
- M6.2 A focused current row loses the current-item fill or the outline.
- M6.3 Arrow, Enter, Space or Delete handling, or the row semantics label, changes.

## Finding 7: equalizer accessibility (area `equalizer`)

- M7.1 A band slider has no semantics label naming its frequency.
- M7.2 The slider semantics value is not the gain in dB.
- M7.3 Two bands share the same label.
- M7.4 Range, divisions or the switch to the custom preset change.

## Finding 8: buffering (area `engine`)

- M8.1 `bufferingStream` is not forwarded or `PlayerController.isBuffering` does not follow it.
- M8.2 The indicator shows for a local file, or for buffering shorter than 400 ms.
- M8.3 The indicator stays after buffering ends, after stop, or after a new load.
- M8.4 The indicator has no semantics label or blocks pointer events on the surface.

## Finding 9: window title (area `window-title`)

- M9.1 After a load, `setTitle` is not called or lacks the media title.
- M9.2 After stop or a failed load the title is not reset to `Dacx`.
- M9.3 `setTitle` is called again when the title has not changed (for example on position ticks).
- M9.4 The custom title bar still shows only `Dacx` with media loaded, or overflows on a long title.
- M9.5 A URL source puts credentials or a query string in the title.
- M9.6 A metadata title that arrives later does not update the title.

## Finding 10: reset (area `settings`)

- M10.1 After `resetAll()` the schema version is absent or not `currentSchemaVersion`.
- M10.2 A new `SettingsService` on the same preferences after a reset changes any default.
- M10.3 Any other key survives the reset.

## Finding 11: tabular figures (area `dock`)

- M11.1 The position label or `SeekDurationLabel` style lacks `FontFeature.tabularFigures()`.
- M11.2 The style loses the theme `bodySmall` size or colour.

## Finding 12: recents cache (area `settings`)

- M12.1 Two reads with no write between them return different list instances.
- M12.2 The cache is stale after add, remove, clear or `resetAll`, or a caller can mutate the returned list.
- M12.3 Order, de-duplication or the size limit change.

## Finding 13: icons and labels (area `queue-drawer`)

- M13.1 A video row shows the music icon, an audio row the movie icon, a URL row loses the link icon, or the current row loses the play icon.
- M13.2 An empty-state recent shows a label different from `PlayableSource.displayName`, or a video recent shows the music icon.
- M13.3 The recent tooltip no longer shows the full path.

## Finding 14: queue header and reveal (area `queue-drawer`)

- M14.1 The header shows no count, a wrong count, a wrong form for one item, or a count for an empty queue.
- M14.2 Opening the drawer with the current item far down leaves it off-screen.
- M14.3 The list jumps again when the queue changes or is reordered while open.
- M14.4 An empty queue or index -1 throws.

## Finding 15: keybind conflict (area `keybinds`)

- M15.1 Reassigning an accelerator that differs only by modifier order or Meta versus Ctrl leaves it on both actions.
- M15.2 `sameAccelerator` treats different keys or modifier sets as equal.
- M15.3 Declining the reassignment changes any binding.

## Finding 16: media info (area `media-info`)

- M16.1 A new row is missing when the property exists, or is blank instead of Unknown when it does not.
- M16.2 Video-only rows show for an audio file.
- M16.3 Bitrate, sample rate or file size are formatted wrongly.
- M16.4 A failing property read stops the dialog from opening.
- M16.5 Real libmpv: the audio fixture reports an empty `audio-codec-name`, `audio-params/samplerate`, `audio-params/channel-count` or `file-size`, or `MediaInfoFormat` cannot format the sample rate or file size.
- M16.6 Real libmpv: a generated video file reports an empty `video-format` or `container-fps`.

## Finding 17: chapter ticks (area `dock`)

- M17.1 Chapters exist but no tick is drawn, a tick is at the wrong fraction, or a chapter at 0 or past the duration is drawn.
- M17.2 Ticks intercept pointer events on the slider.
- M17.3 The hover label omits the chapter title, shows one with no chapters, or picks the wrong chapter at a boundary.
- M17.4 Zero duration or more than 200 chapters throws.
- M17.5 Marker and A-B range rendering change.

## Finding 18: multi-select open (area `launch`)

- M18.1 Picking one file behaves differently from before (playlist import, bookmark capture).
- M18.2 Picking several files plays none, drops some, or changes their order.
- M18.3 An unreadable entry aborts the whole selection.
- M18.4 Cancel changes state.
- M18.5 A playlist file inside a multi-file selection is queued as media.
