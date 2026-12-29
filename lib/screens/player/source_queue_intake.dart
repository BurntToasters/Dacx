part of 'source_load_coordinator.dart';

/// Queue intake: folder scanning, dropped-path expansion and queue
/// insertion. Split from the coordinator to keep the source file bounded.
extension _SourceQueueIntake on SourceLoadCoordinator {
  /// Scans [folder]; null means a newer scan replaced it, [loadStarted] when a
  /// load began while it ran.
  Future<({MediaFolderScanResult result, bool loadStarted})?> scanFolder(
    String folder,
  ) async {
    final scanId = ++_scanSequence;
    final generation = playback.loadGeneration;
    final slowTimer = Timer(const Duration(milliseconds: 400), () {
      if (isMounted() && !isDisposed()) {
        showMessage(l10n().snackScanningFolder);
      }
    });
    final result = await MediaFolderScanner.scan(
      folder,
      maxItems: PlaylistService.maxQueueItems,
    ).whenComplete(slowTimer.cancel);
    if (scanId != _scanSequence) return null;
    return (result: result, loadStarted: playback.loadGeneration != generation);
  }

  void applyDroppedPaths(
    Iterable<String> rawPaths, {
    required SourceOrigin origin,
  }) {
    final batch = DropPathBatchPolicy.fromRawPaths(
      rawPaths: rawPaths,
      windows: Platform.isWindows,
      allowUnc: origin.allowsUnc,
    );
    if (batch.isEmpty) {
      log(
        'drop_file_invalid_path',
        detailsBuilder: () => {'count': rawPaths.length},
        severity: DebugSeverity.warn,
      );
      if (isMounted()) {
        showMessage(l10n().snackCouldNotReadDroppedFile);
      }
      return;
    }
    log(
      'drop_file_received',
      detailsBuilder: () => {
        'path': batch.paths.first,
        'count': batch.paths.length,
        'skipped': batch.skippedCount,
      },
    );
    if (batch.skippedCount > 0 && isMounted()) {
      final l10n = this.l10n();
      showMessage(
        batch.skippedCount == 1
            ? l10n.snackSkippedUnreadableFile
            : l10n.snackSkippedUnreadableFiles(batch.skippedCount),
      );
    }
    unawaited(_applyDroppedPathsExpanded(batch.paths, origin: origin));
  }

  Future<void> _applyDroppedPathsExpanded(
    List<String> paths, {
    required SourceOrigin origin,
  }) async {
    final media = <PlayableSource>[];
    var inaccessible = 0;
    var appendedAfterLoad = false;
    var sawFolder = false;
    var folderTruncated = 0;
    final local = paths
        .where((path) => !PlayableSource.isSupportedUrl(path))
        .toList(growable: false);
    await captureBookmarksFor(local);
    var folders = const <String>{};
    var files = const <String>{};
    try {
      folders = await PathProbe.existingDirectories(local);
      if (!isHeadlessMedia()) files = await PathProbe.existingFiles(local);
    } catch (_) {
      // Fall through: local files count as inaccessible below.
    }
    for (final path in paths) {
      if (PlayableSource.isSupportedUrl(path)) {
        media.add(PlayableSource.url(path));
        continue;
      }
      try {
        if (folders.contains(path)) {
          sawFolder = true;
          final outcome = await scanFolder(path);
          if (outcome == null) return;
          folderTruncated += outcome.result.truncated;
          final scanned = outcome.result.paths
              .map(PlayableSource.file)
              .toList(growable: false);
          if (!outcome.loadStarted) {
            media.addAll(scanned);
          } else if (scanned.isNotEmpty) {
            enqueueSources(
              scanned,
              playNow: false,
              appendOnly: true,
              origin: origin,
            );
            appendedAfterLoad = true;
          }
          continue;
        }
      } catch (_) {
        // Fall through to file handling.
      }
      if (await M3uPlaylist.isImportablePlaylist(path)) {
        try {
          media.addAll(await M3uPlaylist.parseFile(path));
        } catch (e) {
          log(
            'drop_playlist_parse_failed',
            message: e.toString(),
            detailsBuilder: () => {'path': path},
            severity: DebugSeverity.warn,
          );
        }
        continue;
      }
      if (!isHeadlessMedia() && !files.contains(path)) {
        inaccessible++;
        continue;
      }
      media.add(PlayableSource.file(path));
    }
    if (inaccessible > 0 && isMounted()) {
      showMessage(l10n().snackDropPathInaccessible);
    }
    if (media.isEmpty) {
      if (!appendedAfterLoad && isMounted()) {
        if (sawFolder) {
          showMessage(l10n().snackNoSupportedMediaInFolder);
        } else if (inaccessible == 0) {
          showMessage(l10n().snackPlaylistEmptyOrInvalid);
        }
      }
      _reportFolderTruncation(folderTruncated);
      return;
    }
    switch (DropFilePolicy.action(validPathCount: media.length)) {
      case DropFileAction.none:
        break;
      case DropFileAction.loadSingle:
        final only = media.first;
        if (only.isFile) {
          unawaited(_loadFile(only.value, origin: origin));
        } else {
          unawaited(loadSource(only, origin: origin));
        }
      case DropFileAction.enqueuePlayNow:
        enqueueSources(media, playNow: true, origin: origin);
    }
    _reportFolderTruncation(folderTruncated);
  }

  void _reportFolderTruncation(int truncated) {
    if (truncated <= 0 || !isMounted()) return;
    showMessage(
      l10n().snackQueueTruncated(PlaylistService.maxQueueItems, truncated),
    );
  }

  void enqueue(
    List<String> paths, {
    bool playNow = false,
    bool appendOnly = false,
    SourceOrigin origin = SourceOrigin.other,
  }) {
    enqueueSources(
      paths.map(PlayableSource.file).toList(growable: false),
      playNow: playNow,
      appendOnly: appendOnly,
      origin: origin,
    );
  }

  void enqueueSources(
    List<PlayableSource> sources, {
    bool playNow = false,
    bool appendOnly = false,
    SourceOrigin origin = SourceOrigin.other,
  }) {
    if (sources.isEmpty) return;
    final mode = appendOnly
        ? EnqueueMode.append
        : EnqueuePolicy.mode(playNow: playNow, playlistEmpty: playlist.isEmpty);
    switch (mode) {
      case EnqueueMode.replaceAndPlay:
        final candidates = sources
            .where((source) => source.value.trim().isNotEmpty)
            .toList(growable: false);
        final attemptLimit = math.min(
          candidates.length,
          PlaylistService.maxQueueItems,
        );
        // The batch is one user intent. Any external queue edit or stop after
        // this point supersedes it, and a newer replacement always beats an
        // older one even when both were requested before either load started.
        final intentEditRevision = playlist.editRevision;
        final intentStopEpoch = _stopEpoch;
        final intentSourceIntent = _sourceIntentSeq;
        final intentId = ++_replaceIntentSeq;
        _latestReplaceIntentId = intentId;
        final pendingBookmarks = _beginPendingBookmarkBatch(candidates);
        _loadPlays = settings.autoPlay;
        final loadRun = playback.loadQueue.enqueue(() async {
          var openedIndex = -1;
          final failureBatch = candidates.length > 1
              ? _LoadFailureBatch()
              : null;
          bool intentSuperseded(String stage) {
            if (isDisposed()) return true;
            final stopChanged = _stopEpoch != intentStopEpoch;
            final newerReplacement = _latestReplaceIntentId != intentId;
            final queueEdited = playlist.editRevision != intentEditRevision;
            if (!stopChanged && !newerReplacement && !queueEdited) {
              return false;
            }
            log(
              'queue_replace_superseded',
              detailsBuilder: () => {
                'stage': stage,
                'reason': stopChanged
                    ? 'stop'
                    : newerReplacement
                    ? 'newer_replacement'
                    : 'queue_edit',
                'intent_id': intentId,
                'latest_intent_id': _latestReplaceIntentId,
                'expected_edit_revision': intentEditRevision,
                'edit_revision': playlist.editRevision,
              },
            );
            return true;
          }

          bool canReconcileRetainedCurrent() {
            if (isDisposed()) return false;
            if (_latestReplaceIntentId != intentId) return false;
            if (_stopEpoch != intentStopEpoch) return false;
            return _sourceIntentSeq == intentSourceIntent;
          }

          Future<void> stopReconciledCandidate() async {
            _stopEpoch++;
            await _stopAndResetMediaSurface();
          }

          try {
            for (var i = 0; i < attemptLimit; i++) {
              if (intentSuperseded('candidate')) return;
              if (await _loadSourceInternal(
                candidates[i],
                syncPlaylist: false,
                failureBatch: failureBatch,
                origin: origin,
              )) {
                openedIndex = i;
                break;
              }
              if (intentSuperseded('retry')) return;
            }
          } finally {
            if (failureBatch != null) _flushLoadFailureBatch(failureBatch);
          }
          if (openedIndex < 0) return;
          if (intentSuperseded('commit')) {
            if (canReconcileRetainedCurrent()) {
              final retained = playlist.current;
              if (retained == null) {
                // The retained queue is empty. Stop here, inside the same
                // serialized transaction, instead of leaving the candidate
                // playing outside the queue. Do not touch _stopInProgress: a
                // newer stop may own it by the time this await returns.
                await stopReconciledCandidate();
              } else if (player.currentSource != retained) {
                // The user kept their queue but our candidate is playing
                // outside it. Reload the retained current source in this
                // serialized transaction so highlight, Next/Previous and
                // playback agree.
                final loadedRetained = await _loadSourceInternal(
                  retained,
                  syncPlaylist: false,
                  origin: SourceOrigin.queue,
                );
                if (!loadedRetained && canReconcileRetainedCurrent()) {
                  // Validation/open failed before playback switched, so the
                  // canceled candidate is still playing. Reset it only if no
                  // newer replacement/load/stop took over while we tried.
                  await stopReconciledCandidate();
                }
              }
            }
            return;
          }
          final dropped = playlist.runInternalMutation(
            () => playlist.replaceSources(candidates, startIndex: openedIndex),
          );
          if (dropped > 0 && isMounted()) {
            showMessage(
              l10n().snackQueueTruncated(
                PlaylistService.maxQueueItems,
                dropped,
              ),
            );
          }
        });
        // A disposed LoadQueue completes without running the callback, so
        // finish the retention outside the queued work itself.
        unawaited(
          loadRun.whenComplete(
            () => _endPendingBookmarkBatch(pendingBookmarks),
          ),
        );
      case EnqueueMode.append:
        final dropped = playlist.addAllSources(sources);
        showOsd(
          sources.length == 1
              ? l10n().osdAddedToQueue
              : l10n().osdAddedMultipleToQueue(sources.length),
        );
        if (dropped > 0 && isMounted()) {
          showMessage(
            l10n().snackQueueTruncated(PlaylistService.maxQueueItems, dropped),
          );
        }
    }
  }
}

class _LoadFailureBatch {
  int count = 0;
  bool pruneRecents = false;
  String? firstMessage;

  void add(String message) {
    count++;
    firstMessage ??= message;
  }
}
