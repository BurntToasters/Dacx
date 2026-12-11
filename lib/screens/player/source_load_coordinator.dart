import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../l10n/app_localizations.dart';
import '../../models/playable_source.dart';
import '../../playback/bookmark_retention_policy.dart';
import '../../playback/drop_path_batch_policy.dart';
import '../../playback/engine_failure_policy.dart';
import '../../playback/enqueue_policy.dart';
import '../../playback/m3u_playlist.dart';
import '../../playback/media_folder_scanner.dart';
import '../../playback/playback_controller.dart';
import '../../playback/player_controller.dart';
import '../../playback/player_path_utils.dart';
import '../../playback/playlist_advance_policy.dart';
import '../../playback/playlist_sniff.dart';
import '../../playback/resume_playback_policy.dart';
import '../../playback/source_load_open_policy.dart';
import '../../playback/source_load_post_open_policy.dart';
import '../../playback/source_load_pre_open_policy.dart';
import '../../playback/source_load_validation_policy.dart';
import '../../playback/source_open_policy.dart';
import '../../services/advanced_playback_controller.dart';
import '../../services/bookmark_service.dart';
import '../../services/debug_log_service.dart';
import '../../services/path_probe.dart';
import '../../services/player_service.dart';
import '../../services/playlist_service.dart';
import '../../services/seek_preview_service.dart';
import '../../services/settings_service.dart';
import 'media_session_coordinator.dart';
import 'player_file_pickers.dart';
import 'player_messenger.dart';
import 'track_chapter_controller.dart';

const _durationPollInterval = Duration(milliseconds: 50);

typedef SourceLoadLog = void Function(
  String event, {
  DebugLogCategory category,
  String? message,
  Map<String, Object?> Function()? detailsBuilder,
  DebugSeverity severity,
});

class SourceLoadCoordinator {
  SourceLoadCoordinator({
    required this.settings,
    required this.playerService,
    required this.playback,
    required this.player,
    required this.playlist,
    required this.media,
    required this.tracks,
    required this.pickers,
    required this.advancedPlayback,
    required this.seekPreview,
    required this.log,
    required this.isMounted,
    required this.isDisposed,
    required this.isHeadlessMedia,
    required this.update,
    required this.l10n,
    required this.showOsd,
    required this.showMessage,
  }) {
    playlist.addListener(_syncBookmarkRetention);
  }

  final SettingsService settings;
  final IPlayerService playerService;
  final PlaybackController playback;
  final PlayerController player;
  final PlaylistService playlist;
  final MediaSessionCoordinator media;
  final TrackChapterController tracks;
  final PlayerFilePickers pickers;
  final AdvancedPlaybackController advancedPlayback;
  final SeekPreviewService seekPreview;
  final SourceLoadLog log;
  final bool Function() isMounted;
  final bool Function() isDisposed;
  final bool Function() isHeadlessMedia;
  final void Function(VoidCallback fn) update;
  final AppLocalizations Function() l10n;
  final void Function(String message) showOsd;
  final void Function(String message) showMessage;

  bool _stopInProgress = false;
  int _stopEpoch = 0;
  int _replaceIntentSeq = 0;
  int? _latestReplaceIntentId;
  int _sourceIntentSeq = 0;
  String? _activeBookmarkToken;
  int _engineFailureStreak = 0;
  int _scanSequence = 0;
  int _pendingBookmarkSeq = 0;
  final Map<int, Set<String>> _pendingBookmarkPaths = <int, Set<String>>{};
  int? _bookmarkRetentionToken;
  bool _bookmarkRetentionDisposed = false;

  bool get stopInProgress => _stopInProgress;

  /// Called on the first position tick above zero: playback is working.
  void resetEngineFailureStreak() => _engineFailureStreak = 0;

  void releaseActiveBookmark() {
    final token = _activeBookmarkToken;
    if (token == null || token.isEmpty) return;
    _activeBookmarkToken = null;
    unawaited(BookmarkService.stop(token));
  }

  int _beginPendingBookmarkBatch(Iterable<PlayableSource> sources) {
    final id = ++_pendingBookmarkSeq;
    if (_bookmarkRetentionDisposed) return id;
    _pendingBookmarkPaths[id] = <String>{
      for (final source in sources)
        if (source.value.trim().isNotEmpty) source.value.trim(),
    };
    _syncBookmarkRetention();
    return id;
  }

  void _endPendingBookmarkBatch(int? id) {
    if (id == null) return;
    if (_pendingBookmarkPaths.remove(id) == null) return;
    _syncBookmarkRetention();
  }

  /// Keeps bookmarks for the live queue and every pending batch. The queue
  /// listener also covers clear/remove/replace, so retention is released as
  /// soon as an item no longer needs its security scope.
  void _syncBookmarkRetention() {
    if (_bookmarkRetentionDisposed) return;
    final paths = <String>{
      for (final source in playlist.items) source.value,
      for (final pending in _pendingBookmarkPaths.values) ...pending,
    };
    final token = _bookmarkRetentionToken;
    if (paths.isEmpty) {
      _bookmarkRetentionToken = null;
      if (token != null) settings.releaseRetainedBookmarks(token);
      return;
    }
    if (token == null) {
      _bookmarkRetentionToken = settings.retainBookmarksFor(paths);
    } else {
      settings.updateRetainedBookmarks(token, paths);
    }
  }

  /// Releases queue/pending bookmark retention and stops queue updates.
  void dispose() {
    if (_bookmarkRetentionDisposed) return;
    _bookmarkRetentionDisposed = true;
    playlist.removeListener(_syncBookmarkRetention);
    _pendingBookmarkPaths.clear();
    final token = _bookmarkRetentionToken;
    _bookmarkRetentionToken = null;
    if (token != null) settings.releaseRetainedBookmarks(token);
  }

  Future<String> _resolveSandboxedPath(String requestedPath) async {
    final scoped = await resolveBookmarkScope(requestedPath);
    if (scoped.token != null) {
      releaseActiveBookmark();
      _activeBookmarkToken = scoped.token!.isNotEmpty ? scoped.token : null;
    }
    return scoped.path;
  }

  Future<({String path, String? token})> resolveBookmarkScope(
    String requestedPath, {
    bool preserveBookmarkOnFailure = false,
  }) async {
    if (!BookmarkService.isSupported) return (path: requestedPath, token: null);
    final coveringKey = settings.coveringBookmarkKey(requestedPath);
    final bookmarkKey = coveringKey ?? requestedPath;
    final bookmark = settings.fileBookmark(bookmarkKey);
    if (bookmark == null || bookmark.isEmpty) {
      return (path: requestedPath, token: null);
    }
    final resolved = await BookmarkService.resolveAndStart(bookmark);
    if (resolved == null) {
      // A covering folder bookmark may still be valid for siblings. Keep a
      // configured destination grant even when its lookup fails so a repeat
      // screenshot does not silently fall back to another folder.
      if (!preserveBookmarkOnFailure &&
          (coveringKey == null || coveringKey == requestedPath)) {
        settings.removeFileBookmark(requestedPath);
      }
      return (path: requestedPath, token: null);
    }
    final bookmarkToPersist = resolved.refreshed ?? bookmark;
    if (resolved.path != bookmarkKey) {
      settings.setFileBookmark(resolved.path, bookmarkToPersist);
    } else if (resolved.stale && resolved.refreshed != null) {
      settings.setFileBookmark(bookmarkKey, resolved.refreshed!);
    }
    if (coveringKey != null && coveringKey != requestedPath) {
      // The saved bookmark may now point at a moved/renamed folder. The
      // requested child only stays inside the active scope when its safe
      // relative suffix is appended to the resolved root.
      final rebased = _rebaseBookmarkedDescendant(
        requestedPath: requestedPath,
        bookmarkKey: coveringKey,
        resolvedRoot: resolved.path,
      );
      return (path: rebased ?? requestedPath, token: resolved.token);
    }
    return (path: resolved.path, token: resolved.token);
  }

  /// Resolves a directory through its bookmark and reports whether the
  /// resolved target exists. The temporary scope is stopped before returning.
  Future<bool> directoryExistsWithScope(
    String directory, {
    bool preserveBookmarkOnFailure = false,
  }) async {
    final scoped = await resolveBookmarkScope(
      directory,
      preserveBookmarkOnFailure: preserveBookmarkOnFailure,
    );
    try {
      return await PathProbe.directoryExists(scoped.path);
    } finally {
      final token = scoped.token;
      if (token != null && token.isNotEmpty) {
        await BookmarkService.stop(token);
      }
    }
  }

  /// Removes queue entries whose files are gone, resolving saved macOS
  /// bookmarks for paths the sandbox denies to a plain stat.
  Future<int> removeMissingQueueFiles({void Function()? onCurrentRemoved}) {
    return playlist.removeMissingFiles(
      onCurrentRemoved: onCurrentRemoved,
      existingFiles: _existingScopedFiles,
    );
  }

  /// Bookmark-aware existence check used by the queue's Remove Missing action.
  /// Returns the original paths, so callers never see bookmark tokens.
  Future<Set<String>> _existingScopedFiles(List<String> paths) async {
    final existing = <String>{...await PathProbe.existingFiles(paths)};
    if (!BookmarkService.isSupported) return existing;
    for (final path in paths) {
      if (existing.contains(path)) continue;
      final scoped = await resolveBookmarkScope(path);
      try {
        // A scope token means the bookmark resolved; checking the rebased
        // path inside it distinguishes a sandbox denial from a deleted file.
        if (scoped.token != null && await PathProbe.fileExists(scoped.path)) {
          existing.add(path);
        }
      } finally {
        final token = scoped.token;
        if (token != null && token.isNotEmpty) {
          await BookmarkService.stop(token);
        }
      }
    }
    return existing;
  }

  Future<void> captureBookmarkFor(String path) async {
    if (!BookmarkService.isSupported) return;
    final bookmark = await BookmarkService.createBookmark(path);
    if (bookmark != null && bookmark.isNotEmpty) {
      settings.setFileBookmark(path, bookmark);
    }
  }

  void _handleLoadValidationFailure({
    required SourceLoadValidationFailure failure,
    required Map<String, Object?> Function() detailsBuilder,
    _LoadFailureBatch? batch,
  }) {
    final reaction = SourceLoadValidationPolicy.reactionFor(failure);
    if (reaction.logEvent.isNotEmpty) {
      log(
        reaction.logEvent,
        detailsBuilder: detailsBuilder,
        severity: DebugSeverity.warn,
      );
    }
    if (reaction.shouldPruneRecentFiles) {
      if (batch != null) {
        batch.pruneRecents = true;
      } else {
        unawaited(settings.pruneRecentFiles());
      }
    }
    if (!isMounted() || reaction.userMessage == null) return;
    final message = PlayerMessenger.loadUserMessageText(
      l10n(),
      reaction.userMessage!,
    );
    if (batch != null) {
      batch.add(message);
      return;
    }
    showMessage(message);
  }

  void _flushLoadFailureBatch(_LoadFailureBatch batch) {
    if (batch.pruneRecents) {
      unawaited(settings.pruneRecentFiles());
    }
    if (!isMounted() || batch.count == 0) return;
    final message = batch.count == 1
        ? batch.firstMessage!
        : l10n().snackLoadFailuresSummary(batch.count);
    showMessage(message);
  }

  Future<void> openRequestedFile(
    String filePath, {
    bool forcePlay = false,
    SourceOrigin origin = SourceOrigin.forwarded,
  }) async {
    await openRequestedFileRequest(
      OpenFileRequest(path: filePath),
      forcePlay: forcePlay,
      origin: origin,
    );
  }

  Future<void> openRequestedFileRequest(
    OpenFileRequest request, {
    bool forcePlay = false,
    SourceOrigin origin = SourceOrigin.forwarded,
  }) async {
    final bookmark = request.bookmark;
    if (bookmark != null && BookmarkService.isSupported) {
      settings.setFileBookmark(request.path, bookmark);
    }
    final filePath = request.path;
    final trimmed = filePath.trim();
    if (trimmed.isEmpty) return;
    if (player.currentFile == trimmed) {
      log(
        'open_requested_same_file',
        detailsBuilder: () => {
          'path': trimmed,
          'force_play': forcePlay,
          'is_playing': player.isPlaying,
        },
      );
      if (SourceOpenPolicy.shouldResumeSameFile(
        forcePlay: forcePlay,
        isPlaying: player.isPlaying,
      )) {
        unawaited(
          playerService.playPause().catchError((Object e) {
            log(
              'source_load_autoplay_failed',
              category: DebugLogCategory.playback,
              message: e.toString(),
              severity: DebugSeverity.warn,
            );
          }),
        );
        return;
      }
      if (SourceOpenPolicy.shouldRestartSameFile(
        forcePlay: forcePlay,
        isPlaying: player.isPlaying,
      )) {
        await _loadFile(
          trimmed,
          forcePlay: true,
          applyResume: false,
          origin: origin,
        );
        return;
      }
      return;
    }
    log(
      'open_requested',
      detailsBuilder: () => {'path': trimmed, 'force_play': forcePlay},
    );
    await _loadFile(trimmed, forcePlay: forcePlay, origin: origin);
  }

  Future<void> openRequestedFileBatch(List<OpenFileRequest> requests) async {
    if (BookmarkService.isSupported) {
      for (final request in requests) {
        final bookmark = request.bookmark;
        if (bookmark != null) settings.setFileBookmark(request.path, bookmark);
      }
    }
    applyDroppedPaths(
      requests.map((request) => request.path),
      origin: SourceOrigin.forwarded,
    );
  }

  Future<void> _loadFile(
    String filePath, {
    bool forcePlay = false,
    bool applyResume = true,
    SourceOrigin origin = SourceOrigin.other,
  }) {
    return openPathOrPlaylist(
      filePath,
      forcePlay: forcePlay,
      applyResume: applyResume,
      origin: origin,
    );
  }

  Future<void> openPathOrPlaylist(
    String filePath, {
    bool forcePlay = false,
    bool applyResume = true,
    SourceOrigin origin = SourceOrigin.other,
  }) async {
    final trimmed = filePath.trim();
    if (trimmed.isEmpty) return;
    if (PlayableSource.isSupportedUrl(trimmed)) {
      await loadSource(PlayableSource.url(trimmed), forcePlay: forcePlay);
      return;
    }
    if (PlayerPathUtils.isUnsafeOpenPath(trimmed, allowUnc: origin.allowsUnc)) {
      _handleLoadValidationFailure(
        failure: SourceLoadValidationFailure.unsafePath,
        detailsBuilder: () => {'path': trimmed},
      );
      return;
    }
    if (await M3uPlaylist.isImportablePlaylist(trimmed)) {
      await importPlaylistFile(trimmed, playNow: true, origin: origin);
      return;
    }
    await loadSource(
      PlayableSource.file(trimmed),
      forcePlay: forcePlay,
      applyResume: applyResume,
      origin: origin,
    );
  }

  Future<void> importPlaylistFile(
    String playlistPath, {
    required bool playNow,
    SourceOrigin origin = SourceOrigin.other,
  }) async {
    if (PlayerPathUtils.isUnsafeOpenPath(
      playlistPath,
      allowUnc: origin.allowsUnc,
    )) {
      _handleLoadValidationFailure(
        failure: SourceLoadValidationFailure.unsafePath,
        detailsBuilder: () => {'path': playlistPath},
      );
      return;
    }
    try {
      final sources = await M3uPlaylist.parseFile(playlistPath);
      if (sources.isEmpty) {
        if (isMounted()) {
          showMessage(l10n().snackPlaylistEmptyOrInvalid);
        }
        return;
      }
      pickers.rememberLastOpenDirectory(playlistPath);
      media.rememberRecentAndJumpList(playlistPath);
      enqueueSources(sources, playNow: playNow);
      log(
        'playlist_imported',
        detailsBuilder: () => {
          'path': playlistPath,
          'count': sources.length,
          'play_now': playNow,
        },
      );
    } catch (e) {
      log(
        'playlist_import_failed',
        message: e.toString(),
        severity: DebugSeverity.warn,
      );
      if (isMounted()) {
        showMessage(l10n().snackPlaylistImportFailed);
      }
    }
  }

  Future<void> loadSource(
    PlayableSource source, {
    bool forcePlay = false,
    bool syncPlaylist = true,
    bool applyResume = true,
    bool? playOverride,
    SourceOrigin origin = SourceOrigin.other,
  }) {
    _sourceIntentSeq++;
    return playback.loadQueue.enqueue(
      () async {
        await _loadSourceInternal(
          source,
          forcePlay: forcePlay,
          syncPlaylist: syncPlaylist,
          applyResume: applyResume,
          playOverride: playOverride,
          origin: origin,
        );
      },
      onError: (Object e, StackTrace st) {
        log(
          'load_queue_failed',
          message: e.toString(),
          severity: DebugSeverity.warn,
        );
      },
    );
  }

  Future<bool> _loadSourceInternal(
    PlayableSource source, {
    bool forcePlay = false,
    bool syncPlaylist = true,
    bool applyResume = true,
    bool? playOverride,
    _LoadFailureBatch? failureBatch,
    SourceOrigin origin = SourceOrigin.other,
  }) async {
    if (isDisposed()) return false;
    final requestedValue = source.value.trim();
    final normalizedSource = source.isUrl
        ? PlayableSource.url(requestedValue)
        : PlayableSource.file(await _resolveSandboxedPath(requestedValue));
    final normalizedValue = normalizedSource.value;

    final fileExists =
        isHeadlessMedia() ||
        !normalizedSource.isFile ||
        await PathProbe.fileExists(normalizedValue);
    if (isDisposed()) return false;
    // A plain-playlist local file is a queue, never mpv media, whatever its extension.
    if (!isHeadlessMedia() &&
        normalizedSource.isFile &&
        fileExists &&
        await PlaylistSniff.probeFile(normalizedValue) == PlaylistKind.plain) {
      _handleLoadValidationFailure(
        failure: SourceLoadValidationFailure.unsafePath,
        batch: failureBatch,
        detailsBuilder: () => {'path': requestedValue},
      );
      return false;
    }
    final validation = SourceLoadValidationPolicy.validateNormalizedOpen(
      source: source,
      trimmedValue: requestedValue,
      normalizedSource: normalizedSource,
      fileExists: fileExists,
      origin: origin,
    );
    if (!validation.isOk) {
      _handleLoadValidationFailure(
        failure: validation.failure,
        batch: failureBatch,
        detailsBuilder: () => switch (validation.failure) {
          SourceLoadValidationFailure.invalidUrl => {'url': requestedValue},
          SourceLoadValidationFailure.missingFile => {'path': normalizedValue},
          SourceLoadValidationFailure.unsafePath => {'path': requestedValue},
          _ => {'path': requestedValue, 'source': source.value},
        },
      );
      return false;
    }

    int? priorBookmarks;
    try {
      final priorQueue = syncPlaylist ? playlist.capture() : null;
      // The incoming source is not in the queue yet, so it must be retained
      // alongside the queue being replaced before the first prune runs.
      priorBookmarks = syncPlaylist
          ? _beginPendingBookmarkBatch(<PlayableSource>[
              normalizedSource,
              ...?priorQueue?.items,
            ])
          : null;
      if (syncPlaylist) {
        playlist.runInternalMutation(
          () => playlist.setPlayingSource(normalizedSource),
        );
      }
      final queueRevision = playlist.revision;
      void restoreQueue() {
        if (priorQueue == null) return;
        if (playlist.revision != queueRevision) return;
        playlist.runInternalMutation(() => playlist.restore(priorQueue));
      }

      final ext = normalizedSource.extension ?? '';
      log(
        'file_load_started',
        detailsBuilder: () => {
          'source': normalizedValue,
          'source_type': normalizedSource.type.name,
          'extension': ext,
        },
      );
      if (SourceLoadOpenPolicy.shouldWarnUnrecognizedExtension(
        isFile: normalizedSource.isFile,
        ext: ext,
      )) {
        log(
          'file_load_unrecognized_extension',
          detailsBuilder: () => {'extension': ext, 'path': normalizedValue},
          severity: DebugSeverity.warn,
        );
        if (isMounted()) {
          showMessage(l10n().snackUnsupportedFileType);
        }
      }
      final gen = playback.beginLoad();
      media.resetArtForNewLoad();
      if (SourceLoadPreOpenPolicy.shouldAbortBeforeOpen(
        mounted: isMounted(),
        isDisposed: isDisposed(),
      )) {
        restoreQueue();
        return false;
      }
      persistResumePosition();
      playback.chapterGate.invalidate();
      update(() {
        player.beginSourceLoad(normalizedSource, ext);
        media.clearDisplayMetadata();
      });
      await advancedPlayback.setSource(normalizedSource);
      log(
        'media_type_initial_state',
        detailsBuilder: () => {
          'is_audio_file': player.isAudioFile,
          'has_video_output': false,
        },
      );

      try {
        player.fileOpenInProgress = true;
        tracks.resetMixLoadState();
        await playerService.setProperty('lavfi-complex', '');
        player.mixActive = false;
        final open = SourceOpenPolicy.paramsFor(
          normalizedPath: normalizedValue,
          forcePlay: forcePlay,
          autoPlaySetting: settings.autoPlay,
          playOverride: playOverride,
        );
        await playerService.open(
          open.path,
          play: open.play,
          allowUnc: origin.allowsUnc,
        );
        // Re-apply after open because libmpv may reset per-file properties.
        await advancedPlayback.applyForCurrentSource();
      } catch (e) {
        final failureKind = SourceLoadFailurePolicy.classify(e);
        final failureReaction = SourceLoadOpenPolicy.openFailureReaction(
          kind: failureKind,
          isLoadCurrent: playback.isLoadCurrent(gen),
          mounted: isMounted(),
        );
        log(
          SourceLoadFailurePolicy.logEvent(failureKind),
          message: e.toString(),
          detailsBuilder: () => {'source': normalizedValue},
          severity: failureReaction.logAsWarning
              ? DebugSeverity.warn
              : DebugSeverity.error,
        );
        restoreQueue();
        if (!failureReaction.shouldUpdateUi) return false;
        await advancedPlayback.setSource(null);
        if (!isMounted()) return false;
        update(player.clearSourceOnLoadFailure);
        unawaited(seekPreview.setSource(null));
        final failureMessage = PlayerMessenger.loadUserMessageText(
          l10n(),
          SourceLoadFailurePolicy.userMessage(failureKind),
        );
        if (failureBatch != null) {
          failureBatch.add(failureMessage);
        } else {
          showMessage(failureMessage);
        }
        return false;
      } finally {
        player.fileOpenInProgress = false;
      }

      if (_stopInProgress) return true;

      final postOpen = SourceLoadPostOpenPolicy.plan(
        isLoadCurrent: playback.isLoadCurrent(gen),
        isDisposed: isDisposed(),
        mounted: isMounted(),
        normalizedSource: normalizedSource,
        isAudioFile: player.isAudioFile,
      );
      final followUp = SourceLoadPostOpenPolicy.followUpFor(postOpen);
      if (!postOpen.shouldProceed) {
        return true;
      }
      tracks.cacheTracksForCurrentLoad(playerService.currentTracks, gen: gen);

      if (followUp.shouldClearSeekPreview) {
        unawaited(seekPreview.setSource(null));
      } else if (followUp.seekPreviewPath != null) {
        unawaited(seekPreview.setSource(followUp.seekPreviewPath));
      }

      log(
        'file_load_succeeded',
        detailsBuilder: () => {
          'source': normalizedValue,
          'source_type': normalizedSource.type.name,
          'auto_play': settings.autoPlay,
        },
      );

      try {
        if (followUp.shouldPersistRecent) {
          media.rememberRecentAndJumpList(normalizedValue);
        }
        if (followUp.shouldRememberOpenDirectory) {
          pickers.rememberLastOpenDirectory(normalizedValue);
        }
        log(
          followUp.recentPersistLogEvent,
          category: DebugLogCategory.settings,
          detailsBuilder: () => {'source': normalizedValue},
        );
      } catch (e) {
        log(
          'recent_file_persist_failed',
          category: DebugLogCategory.settings,
          message: e.toString(),
          detailsBuilder: () => {'source': normalizedValue},
          severity: DebugSeverity.warn,
        );
      }

      if (followUp.shouldRefreshUi) {
        update(() {});
      }

      player.resumePathInProgress = followUp.resumeTrackingPath;
      await tracks.applyMergedAudioFilters(gen: gen);
      await tracks.refreshChapters(gen: gen);
      await tracks.applyMultiAudioMix(gen: gen);
      if (followUp.shouldApplyResume && applyResume) {
        await _maybeApplyResume(normalizedValue, gen: gen);
      }
      unawaited(media.refreshMetadata(normalizedSource, gen: gen));
      return true;
    } finally {
      _endPendingBookmarkBatch(priorBookmarks);
    }
  }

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
    for (final path in paths) {
      if (PlayableSource.isSupportedUrl(path)) {
        media.add(PlayableSource.url(path));
        continue;
      }
      await captureBookmarkFor(path);
      try {
        if (await PathProbe.directoryExists(path)) {
          final outcome = await scanFolder(path);
          if (outcome == null) continue;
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
      if (!isHeadlessMedia()) {
        try {
          if (!await PathProbe.fileExists(path)) {
            inaccessible++;
            continue;
          }
        } catch (_) {
          inaccessible++;
          continue;
        }
      }
      media.add(PlayableSource.file(path));
    }
    if (inaccessible > 0 && isMounted()) {
      showMessage(l10n().snackDropPathInaccessible);
    }
    if (media.isEmpty) {
      if (!appendedAfterLoad && isMounted()) {
        showMessage(l10n().snackPlaylistEmptyOrInvalid);
      }
      return;
    }
    switch (DropFilePolicy.action(validPathCount: media.length)) {
      case DropFileAction.none:
        return;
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
  }

  // ── Resume position ─────────────────────────────────

  void persistResumePosition({bool requirePlaying = false}) {
    if (!settings.resumePlaybackEnabled) return;
    if (requirePlaying && !player.isPlaying) return;
    final path = player.resumePathInProgress;
    if (path == null) return;
    final action = ResumePlaybackPolicy.persistAction(
      position: player.position,
      duration: player.duration,
    );
    switch (action) {
      case ResumePersistAction.skip:
        return;
      case ResumePersistAction.clear:
        settings.saveResumePosition(path, null);
      case ResumePersistAction.save:
        settings.saveResumePosition(path, player.position.inMilliseconds);
    }
  }

  Future<void> _maybeApplyResume(String path, {int? gen}) async {
    if (gen != null && !playback.isLoadCurrent(gen)) return;
    final l10n = this.l10n();
    final ms = settings.resumePositionFor(path);
    var action = ResumePlaybackPolicy.applyAction(
      resumeMs: ms,
      durationMs: player.duration.inMilliseconds,
    );
    for (
      var i = 0;
      i < ResumePlaybackPolicy.durationPollAttempts &&
          action == ResumeApplyAction.waitForDuration;
      i++
    ) {
      await Future<void>.delayed(_durationPollInterval);
      if (isDisposed() ||
          player.currentFile != path ||
          (gen != null && !playback.isLoadCurrent(gen))) {
        return;
      }
      action = ResumePlaybackPolicy.applyAction(
        resumeMs: ms,
        durationMs: player.duration.inMilliseconds,
      );
    }
    switch (action) {
      case ResumeApplyAction.skip:
      case ResumeApplyAction.waitForDuration:
        return;
      case ResumeApplyAction.clearStored:
        settings.saveResumePosition(path, null);
        return;
      case ResumeApplyAction.seek:
        break;
    }
    if (gen != null && !playback.isLoadCurrent(gen)) return;
    try {
      await playerService.seek(Duration(milliseconds: ms!));
      if (isMounted() && (gen == null || playback.isLoadCurrent(gen))) {
        showOsd(
          l10n.osdResumedAt(
            ResumePlaybackPolicy.formatHms(Duration(milliseconds: ms)),
          ),
        );
      }
    } catch (e) {
      log(
        'resume_seek_failed',
        message: e.toString(),
        severity: DebugSeverity.warn,
      );
    }
  }

  /// Stops the engine and resets the media surface. Callers own queue ordering
  /// and the stop-intent flags; this body is safe inside an active load
  /// transaction because it never enqueues more load-queue work.
  Future<void> _stopAndResetMediaSurface() async {
    if (isDisposed()) return;
    playback.beginLoad();
    persistResumePosition();
    await playerService.setProperty('lavfi-complex', '');
    player.mixActive = false;
    await playerService.stop();
    await advancedPlayback.setSource(null);
    unawaited(seekPreview.setSource(null));
    media.clearSession();
    if (!isMounted() || isDisposed()) return;
    update(() {
      player.clearMediaSurface();
      media.clearDisplayMetadata();
    });
  }

  Future<void> stopPlaybackAndResetUi() async {
    _stopInProgress = true;
    _stopEpoch++;
    playback.beginLoad();
    try {
      await playback.loadQueue.enqueue(
        _stopAndResetMediaSurface,
        onError: (Object e, StackTrace st) {
          log(
            'stop_queue_failed',
            message: e.toString(),
            severity: DebugSeverity.warn,
          );
        },
      );
    } finally {
      _stopInProgress = false;
    }
  }

  // ── Playlist ────────────────────────────────────────

  /// Engine error confirmed as a failed load for [generation]: show one
  /// message, then advance the queue or stop when nothing else can play.
  Future<void> handleEngineLoadFailure(int generation) async {
    if (isDisposed() || !playback.isLoadCurrent(generation)) return;
    final source = player.currentSource;
    if (source == null || _stopInProgress) return;
    _engineFailureStreak++;
    log(
      'engine_load_failed',
      severity: DebugSeverity.warn,
      detailsBuilder: () => {
        'source': source.value,
        'streak': _engineFailureStreak,
      },
    );
    if (isMounted()) {
      final l10n = this.l10n();
      showMessage(
        source.isUrl
            ? l10n.snackStreamPlaybackFailed
            : PlayerMessenger.loadUserMessageText(
                l10n,
                SourceLoadUserMessageKind.openFailed,
              ),
      );
    }
    final lapDone = EngineFailurePolicy.shouldStopAfterFailure(
      consecutiveFailures: _engineFailureStreak,
      queueLength: playlist.length,
    );
    if (!lapDone &&
        playlist.length > 1 &&
        PlaylistAdvancePolicy.shouldAdvanceOnCompleted(settings.loopMode) &&
        await advancePlaylist(1)) {
      return;
    }
    _engineFailureStreak = 0;
    await stopPlaybackAndResetUi();
  }

  /// Moves [delta] items in queue order and loads the first playable one.
  /// Unplayable items are skipped, each attempt at most once per queue item,
  /// and their messages are shown as one batch. Returns whether one loaded.
  Future<bool> advancePlaylist(int delta) async {
    if (playlist.isEmpty) return false;
    _sourceIntentSeq++;
    var loaded = false;
    await playback.loadQueue.enqueue(
      () async {
        if (isDisposed() || playlist.isEmpty) return;
        final wrap = PlaylistAdvancePolicy.shouldWrapQueue(settings.loopMode);
        final attempts = playlist.length;
        final batch = _LoadFailureBatch();
        final priorQueue = playlist.capture();
        var queueRevision = playlist.revision;
        var advanced = false;
        var showedOsd = false;
        try {
          for (var attempt = 0; attempt < attempts; attempt++) {
            // Only our own advances belong to this transaction. A user edit
            // must neither be rolled back nor followed by more stale skips.
            if (isDisposed() || playlist.revision != queueRevision) break;
            final next = playlist.runInternalMutation(
              () => playlist.advance(delta, wrap: wrap),
            );
            if (next == null) break;
            advanced = true;
            queueRevision++;
            // Listeners can also edit the queue synchronously during advance.
            if (playlist.revision != queueRevision) break;
            if (!showedOsd) {
              showedOsd = true;
              final l10n = this.l10n();
              showOsd(
                delta > 0 ? l10n.osdNextInQueue : l10n.osdPreviousInQueue,
              );
            }
            loaded = await _loadSourceInternal(
              next,
              syncPlaylist: false,
              failureBatch: batch,
              origin: SourceOrigin.queue,
            );
            if (loaded) break;
          }
        } finally {
          if (!loaded &&
              advanced &&
              !isDisposed() &&
              playlist.revision == queueRevision) {
            playlist.runInternalMutation(() => playlist.restore(priorQueue));
          }
          _flushLoadFailureBatch(batch);
        }
      },
      onError: (Object e, StackTrace st) {
        log(
          'load_queue_failed',
          message: e.toString(),
          severity: DebugSeverity.warn,
        );
      },
    );
    return loaded;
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

/// Rebases [requestedPath] under [resolvedRoot] using only the safe relative
/// suffix below [bookmarkKey]. Returns null when the path is not a plain
/// descendant, so a `..`, `.`, empty or NUL segment can never escape the scope.
String? _rebaseBookmarkedDescendant({
  required String requestedPath,
  required String bookmarkKey,
  required String resolvedRoot,
}) {
  final requested = BookmarkRetentionPolicy.normalizePosix(requestedPath);
  final key = BookmarkRetentionPolicy.normalizePosix(bookmarkKey);
  final root = BookmarkRetentionPolicy.normalizePosix(resolvedRoot);
  if (requested.isEmpty || key.isEmpty || root.isEmpty) return null;
  if (requested == key) return root;
  final prefix = '$key/';
  if (!requested.startsWith(prefix)) return null;
  final suffix = requested.substring(key.length);
  final segments = suffix.split('/');
  for (var i = 1; i < segments.length; i++) {
    final segment = segments[i];
    if (segment.isEmpty ||
        segment == '.' ||
        segment == '..' ||
        segment.contains('\x00')) {
      return null;
    }
  }
  return root.endsWith('/') ? '$root${suffix.substring(1)}' : '$root$suffix';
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
