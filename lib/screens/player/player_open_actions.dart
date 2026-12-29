import 'dart:async';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../l10n/app_localizations.dart';
import '../../models/playable_source.dart';
import '../../playback/file_picker_path.dart';
import '../../playback/m3u_playlist.dart';
import '../../playback/player_path_utils.dart';
import '../../playback/source_load_validation_policy.dart';
import '../../services/debug_log_service.dart';
import '../../services/path_probe.dart';
import '../../services/playlist_service.dart';
import '../../services/settings_service.dart';
import 'player_file_pickers.dart';
import 'player_log.dart';
import 'source_load_coordinator.dart';

class PlayerOpenActions {
  PlayerOpenActions({
    required this.settings,
    required this.pickers,
    required this.sourceLoad,
    required this.playlist,
    required this.hasCurrentFile,
    required this.log,
    required this.isMounted,
    required this.isDisposed,
    required this.l10n,
    required this.showMessage,
    required this.promptForUrl,
    required this.confirmClearQueue,
    required this.clearJumpList,
    required this.clearStoredErrors,
  });

  final SettingsService settings;
  final PlayerFilePickers pickers;
  final SourceLoadCoordinator sourceLoad;
  final PlaylistService Function() playlist;
  final bool Function() hasCurrentFile;
  final PlayerDebugLog log;
  final bool Function() isMounted;
  final bool Function() isDisposed;
  final AppLocalizations Function() l10n;
  final void Function(String message) showMessage;
  final Future<String?> Function() promptForUrl;
  final Future<bool?> Function() confirmClearQueue;
  final void Function() clearJumpList;
  final void Function() clearStoredErrors;
  bool _openingUrl = false;

  Future<void> openFile() async {
    log('file_picker_open_requested');
    try {
      final picked = await pickers.pickMediaFiles();
      if (picked.isEmpty) {
        log('file_picker_cancelled');
        return;
      }
      if (picked.length > 1) {
        await _openPickedFiles(picked);
        return;
      }
      final path = FilePickerPath.fromPlatformFilePath(picked.first);
      if (path == null) {
        log('file_picker_invalid_path', severity: DebugSeverity.warn);
        if (isMounted()) {
          showMessage(l10n().snackCouldNotReadSelectedFile);
        }
        return;
      }

      await sourceLoad.captureBookmarkFor(path);
      await sourceLoad.openPathOrPlaylist(
        path,
        origin: SourceOrigin.fileDialog,
      );
    } on PlatformException catch (e) {
      _reportPickerException('file_picker_platform_exception', e);
    } catch (e) {
      log(
        'file_picker_failed',
        message: e.toString(),
        severity: DebugSeverity.error,
      );
      if (isMounted()) {
        showMessage(l10n().snackUnableToOpenFilePicker);
      }
    }
  }

  /// Several picked files: playlists and unreadable entries are skipped, the
  /// rest play first-to-last in pick order (same as a multi-file drop).
  Future<void> _openPickedFiles(List<String?> picked) async {
    final paths = <String>[];
    for (final raw in picked) {
      final path = FilePickerPath.fromPlatformFilePath(raw);
      if (path == null) {
        log('file_picker_invalid_path', severity: DebugSeverity.warn);
        continue;
      }
      if (await M3uPlaylist.isImportablePlaylist(path)) {
        log(
          'file_picker_playlist_skipped',
          detailsBuilder: () => {'path': path},
        );
        continue;
      }
      paths.add(path);
    }
    if (paths.isEmpty) {
      if (isMounted()) {
        showMessage(l10n().snackCouldNotReadSelectedFile);
      }
      return;
    }
    pickers.rememberLastOpenDirectory(paths.first);
    await sourceLoad.captureBookmarksFor(paths);
    sourceLoad.enqueue(paths, playNow: true, origin: SourceOrigin.fileDialog);
  }

  Future<void> openFolder({bool playNow = true}) async {
    log('folder_picker_open_requested');
    try {
      final folder = await pickers.pickFolder();
      if (folder == null || folder.trim().isEmpty) {
        log('folder_picker_cancelled');
        return;
      }
      if (!isMounted()) return;
      final strings = l10n();
      settings.lastOpenDirectory = folder.trim();
      await sourceLoad.captureBookmarkFor(folder.trim());
      // A missing or unreachable folder is a scan failure, not an empty one.
      if (!await PathProbe.directoryExists(folder.trim())) {
        log('folder_picker_missing', severity: DebugSeverity.warn);
        if (isMounted()) {
          showMessage(
            strings.snackFolderScanFailed(strings.folderScanMissingDetail),
          );
        }
        return;
      }
      final outcome = await sourceLoad.scanFolder(folder.trim());
      if (outcome == null || !isMounted()) return;
      final scan = outcome.result;
      if (scan.paths.isEmpty) {
        if (isMounted()) {
          showMessage(strings.snackNoSupportedMediaInFolder);
        }
        return;
      }
      sourceLoad.enqueue(
        scan.paths,
        playNow: outcome.loadStarted ? false : playNow,
        appendOnly: outcome.loadStarted,
        origin: SourceOrigin.folderDialog,
      );
      if (isMounted() && (scan.skipped > 0 || scan.truncated > 0)) {
        final parts = <String>[];
        if (scan.skipped > 0) {
          parts.add(strings.snackFolderScanSkipped(scan.skipped));
        }
        if (scan.truncated > 0) {
          parts.add(
            strings.snackQueueTruncated(
              PlaylistService.maxQueueItems,
              scan.truncated,
            ),
          );
        }
        showMessage(parts.join(' '));
      }
    } on PlatformException catch (e) {
      final detail = (e.message == null || e.message!.trim().isEmpty)
          ? e.code
          : e.message!.trim();
      log(
        'folder_picker_platform_exception',
        message: detail,
        severity: DebugSeverity.error,
      );
      if (isMounted()) {
        showMessage(l10n().snackFolderScanFailed(detail));
      }
    } catch (e) {
      log(
        'folder_picker_failed',
        message: e.toString(),
        severity: DebugSeverity.error,
      );
      if (isMounted()) {
        showMessage(l10n().snackFolderScanFailed(e.toString()));
      }
    }
  }

  Future<void> openUrl() async {
    if (_openingUrl) return;
    _openingUrl = true;
    try {
      final strings = l10n();
      final url = await promptForUrl();
      if (!isMounted()) return;
      final trimmed = url?.trim() ?? '';
      if (trimmed.isEmpty) return;
      if (!PlayableSource.isSupportedUrl(trimmed)) {
        if (isMounted()) {
          showMessage(strings.snackInvalidStreamUrl);
        }
        return;
      }
      await sourceLoad.loadSource(PlayableSource.url(trimmed));
    } finally {
      _openingUrl = false;
    }
  }

  Future<void> openPlaylistPicker({bool playNow = true}) async {
    log('playlist_picker_open_requested');
    try {
      final path = await pickers.pickPlaylistFile();
      if (path == null) return;
      await sourceLoad.captureBookmarkFor(path);
      final parent = p.dirname(path);
      if (parent.isNotEmpty && parent != path) {
        await sourceLoad.captureBookmarkFor(parent);
      }
      await sourceLoad.importPlaylistFile(
        path,
        playNow: playNow,
        origin: SourceOrigin.fileDialog,
      );
    } on PlatformException catch (e) {
      _reportPickerException('playlist_picker_platform_exception', e);
    } catch (e) {
      log(
        'playlist_picker_failed',
        message: e.toString(),
        severity: DebugSeverity.error,
      );
      if (isMounted()) {
        showMessage(l10n().snackUnableToOpenFilePicker);
      }
    }
  }

  Future<void> exportPlaylistQueue() async {
    if (playlist().isEmpty) return;
    log('playlist_export_requested', category: DebugLogCategory.ui);
    final strings = l10n();
    try {
      final items = playlist().items;
      final omitted = M3uPlaylist.omittedCount(items);
      final content = M3uPlaylist.encode(items);
      final path = await pickers.pickPlaylistSavePath(
        dialogTitle: strings.buttonSavePlaylist,
        content: content,
      );
      if (path == null) return;
      pickers.rememberLastOpenDirectory(path);
      if (!isMounted()) return;
      showMessage(
        omitted > 0
            ? strings.snackPlaylistExportSavedSkipped(omitted)
            : strings.snackPlaylistExportSaved,
      );
      log(
        'playlist_exported',
        detailsBuilder: () => {
          'path': path,
          'count': '${items.length}',
          'omitted': '$omitted',
        },
      );
    } on PlatformException catch (e) {
      log(
        'playlist_export_platform_exception',
        message: e.message ?? e.code,
        severity: DebugSeverity.error,
      );
      if (isMounted()) {
        showMessage(strings.snackPlaylistExportFailed);
      }
    } catch (e) {
      log(
        'playlist_export_failed',
        message: e.toString(),
        severity: DebugSeverity.error,
      );
      if (isMounted()) {
        showMessage(strings.snackPlaylistExportFailed);
      }
    }
  }

  void loadRecentFile(String path) {
    unawaited(settings.pruneRecentFiles());
    log('recent_file_open_requested', detailsBuilder: () => {'path': path});
    final source = PlayableSource.fromStored(path);
    if (source == null) return;
    if (_isLoadedSource(source)) {
      unawaited(_resumeLoadedIfNeeded());
      return;
    }
    if (source.isUrl) {
      unawaited(sourceLoad.loadSource(source, origin: SourceOrigin.recents));
    } else {
      unawaited(
        sourceLoad.openRequestedFileRequest(
          OpenFileRequest(path: source.value),
          origin: SourceOrigin.recents,
        ),
      );
    }
  }

  /// Clears the list everywhere it is kept. Stored errors can hold file paths,
  /// so they go too, as they do when clearing from Settings.
  void clearRecentFiles() {
    log('recent_files_cleared');
    settings.clearRecentFiles();
    clearJumpList();
    clearStoredErrors();
  }

  Future<void> reopenLastFile() async {
    await settings.pruneRecentFiles();
    if (!isMounted() || isDisposed()) return;
    final recents = settings.recentFiles;
    if (recents.isEmpty) {
      log('reopen_last_fallback_open_picker', category: DebugLogCategory.ui);
      await openFile();
      return;
    }
    final lastPath = recents.first;
    log(
      'reopen_last_requested',
      category: DebugLogCategory.ui,
      detailsBuilder: () => {'path': lastPath},
    );
    final source = PlayableSource.fromStored(lastPath);
    if (source == null) return;
    if (_isLoadedSource(source)) {
      await _resumeLoadedIfNeeded();
      return;
    }
    if (source.isUrl) {
      await sourceLoad.loadSource(source, origin: SourceOrigin.recents);
    } else {
      await sourceLoad.openRequestedFileRequest(
        OpenFileRequest(path: source.value),
        origin: SourceOrigin.recents,
      );
    }
  }

  bool _isLoadedSource(PlayableSource source) {
    final current = sourceLoad.player.currentSource;
    return current != null && current.value == source.value;
  }

  /// Auto-play on: resume a paused file, or start an ended one from the start.
  /// A playing file, or the same file still opening, is left alone.
  Future<void> _resumeLoadedIfNeeded() async {
    final player = sourceLoad.player;
    if (player.fileOpenInProgress || sourceLoad.playback.loadQueue.isBusy) {
      return;
    }
    if (player.isPlaying || !settings.autoPlay) return;
    final duration = player.duration;
    final atEnd =
        duration.inMilliseconds > 0 &&
        player.position.inMilliseconds >= duration.inMilliseconds - 500;
    try {
      if (atEnd) {
        await sourceLoad.playerService.seek(Duration.zero);
      }
      await sourceLoad.playerService.play();
    } catch (e) {
      log(
        'reopen_loaded_play_failed',
        message: e.toString(),
        severity: DebugSeverity.warn,
      );
    }
  }

  Future<void> clearQueueWithConfirmation() async {
    if (playlist().isEmpty) return;
    final confirmed = await confirmClearQueue();
    if (confirmed != true || !isMounted()) return;
    final wasPlaying = hasCurrentFile();
    playlist().clear();
    if (wasPlaying) {
      await sourceLoad.stopPlaybackAndResetUi();
    }
  }

  Future<void> removeMissingQueueItems() async {
    var currentRemoved = false;
    final removed = await sourceLoad.removeMissingQueueFiles(
      onCurrentRemoved: () => currentRemoved = true,
    );
    if (!isMounted()) return;
    if (playlist().isEmpty) {
      unawaited(sourceLoad.stopPlaybackAndResetUi());
    } else if (currentRemoved && hasCurrentFile()) {
      final next = playlist().current;
      if (next != null) {
        unawaited(
          sourceLoad.loadSource(
            next,
            forcePlay: sourceLoad.keepsPlaying,
            syncPlaylist: false,
            origin: SourceOrigin.queue,
          ),
        );
      }
    }
    showMessage(l10n().snackQueueRemovedMissing(removed));
  }

  Future<void> removeQueueItem(int index) async {
    final wasCurrent = index == playlist().index;
    playlist().removeAt(index);
    if (!wasCurrent) return;
    final next = playlist().current;
    if (next == null) {
      await sourceLoad.stopPlaybackAndResetUi();
      return;
    }
    // After Stop the queue only loses the item; nothing starts by itself.
    if (!hasCurrentFile()) return;
    await sourceLoad.loadSource(
      next,
      forcePlay: sourceLoad.keepsPlaying,
      syncPlaylist: false,
      origin: SourceOrigin.queue,
    );
  }

  Future<void> pickFilesToEnqueue() async {
    try {
      final paths = await pickers.pickFilesToEnqueue();
      if (paths.isEmpty) return;
      final sources = <PlayableSource>[];
      for (final path in paths) {
        await sourceLoad.captureBookmarkFor(path);
        if (await M3uPlaylist.isImportablePlaylist(path)) {
          try {
            sources.addAll(await M3uPlaylist.parseFile(path));
          } catch (e) {
            log(
              'enqueue_playlist_parse_failed',
              message: e.toString(),
              detailsBuilder: () => {'path': path},
              severity: DebugSeverity.warn,
            );
          }
        } else {
          sources.add(PlayableSource.file(path));
        }
      }
      pickers.rememberLastOpenDirectory(paths.first);
      if (sources.isEmpty) {
        if (isMounted()) {
          showMessage(l10n().snackPlaylistEmptyOrInvalid);
        }
        return;
      }
      sourceLoad.enqueueSources(sources, origin: SourceOrigin.fileDialog);
    } on PlatformException catch (e) {
      _reportPickerException('enqueue_picker_platform_exception', e);
    } catch (e) {
      log(
        'enqueue_picker_failed',
        message: e.toString(),
        severity: DebugSeverity.error,
      );
      if (isMounted()) {
        showMessage(l10n().snackUnableToOpenFilePicker);
      }
    }
  }

  void _reportPickerException(String event, PlatformException e) {
    log(event, message: e.message ?? e.code, severity: DebugSeverity.error);
    if (!isMounted()) return;
    final rawDetail = e.message?.trim();
    final detail = rawDetail == null || rawDetail.isEmpty ? e.code : rawDetail;
    showMessage(l10n().snackFilePickerFailed(detail));
  }
}
