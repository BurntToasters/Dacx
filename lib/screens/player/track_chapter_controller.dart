import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';

import '../../l10n/app_localizations.dart';
import '../../models/chapter_info.dart';
import '../../models/playable_source.dart';
import '../../playback/chapter_list_loader.dart';
import '../../playback/chapter_navigation_policy.dart';
import '../../playback/playback_controller.dart';
import '../../playback/playback_mix_policy.dart';
import '../../playback/player_audio_session.dart';
import '../../playback/player_controller.dart';
import '../../playback/source_load_validation_policy.dart';
import '../../playback/track_cycle_policy.dart';
import '../../playback/track_label.dart';
import '../../services/debug_log_service.dart';
import '../../services/player_service.dart';
import '../../services/settings_service.dart';
import 'player_file_pickers.dart';

const _mixReloadDelay = Duration(milliseconds: 200);

typedef TrackChapterLog = void Function(
  String event, {
  String? message,
  Map<String, Object?> Function()? detailsBuilder,
  DebugSeverity severity,
});

typedef AudioTrackPickerRequest = ({
  List<AudioTrack> tracks,
  String? currentId,
  int loadGeneration,
});
typedef SubtitleTrackPickerRequest = ({
  List<SubtitleTrack> tracks,
  String? currentId,
  int loadGeneration,
});
typedef ChapterPickerRequest = ({
  List<ChapterInfo> chapters,
  int loadGeneration,
});

class TrackChapterController {
  TrackChapterController({
    required this.settings,
    required this.playerService,
    required this.audioSession,
    required this.player,
    required this.playback,
    required this.pickers,
    required this.log,
    required this.isMounted,
    required this.isDisposed,
    required this.update,
    required this.l10n,
    required this.showOsd,
    required this.showMessage,
    required this.syncIdleInhibit,
    required this.captureBookmark,
    required this.reloadSourceForMixChange,
    required this.refreshMetadata,
  });

  final SettingsService settings;
  final IPlayerService playerService;
  final PlayerAudioSession audioSession;
  final PlayerController player;
  final PlaybackController playback;
  final PlayerFilePickers pickers;
  final TrackChapterLog log;
  final bool Function() isMounted;
  final bool Function() isDisposed;
  final void Function(VoidCallback fn) update;
  final AppLocalizations Function() l10n;
  final void Function(String message) showOsd;
  final void Function(String message) showMessage;
  final VoidCallback syncIdleInhibit;
  final Future<void> Function(String path) captureBookmark;
  final Future<void> Function(PlayableSource source) reloadSourceForMixChange;
  final Future<void> Function(PlayableSource source) refreshMetadata;

  final _mixLoadState = PlaybackMixLoadState();
  bool _mixReloadInFlight = false;
  String? _rememberedSubtitleId;

  bool _selectionContextCurrent(int generation) =>
      isMounted() && !isDisposed() && playback.isLoadCurrent(generation);

  bool _sameSource(PlayableSource? a, PlayableSource? b) =>
      identical(a, b) ||
      (a != null && b != null && a.type == b.type && a.value == b.value);

  /// The remembered track when it still exists, else the first real track.
  SubtitleTrack _subtitleToRestore(List<SubtitleTrack> subtitles) {
    final remembered = _rememberedSubtitleId;
    for (final track in subtitles) {
      if (remembered != null && track.id == remembered) return track;
    }
    return subtitles.firstWhere(
      (t) => t.id != 'no' && t.id != 'auto',
      orElse: SubtitleTrack.auto,
    );
  }

  void onAlbumArtTracks(Tracks tracks) {
    final artChange = player.onTracksStream(tracks);
    if (artChange.uiChanged) {
      update(() {});
      log(
        'album_art_track_changed',
        detailsBuilder: () => {
          'has_album_art_track': artChange.hasAlbumArt,
          'track_id': artChange.trackId,
        },
      );
    }

    if (!player.isAudioFile || !artChange.uiChanged) return;

    final albumArtTrack = PlayerController.firstEmbeddedAlbumArtTrack(tracks);
    if (albumArtTrack != null) {
      final gen = playback.loadGeneration;
      unawaited(
        playerService
            .setVideoTrack(albumArtTrack)
            .then((_) async {
              // Let the album-art track settle before exporting for OS chrome.
              await Future<void>.delayed(const Duration(milliseconds: 120));
              if (!isMounted() ||
                  isDisposed() ||
                  !playback.isLoadCurrent(gen)) {
                return;
              }
              final source = player.currentSource;
              if (source != null && settings.mediaSessionEnabled) {
                unawaited(refreshMetadata(source));
              }
            })
            .catchError((Object e) {
              log(
                'album_art_track_select_failed',
                message: e.toString(),
                severity: DebugSeverity.warn,
              );
            }),
      );
    }
  }

  void resetMixLoadState() => _mixLoadState.reset();

  String trackLabel(String? title, String? language, String fallbackId) =>
      formatTrackLabel(
        title: title,
        language: language,
        fallbackId: fallbackId,
        fallbackLabel: l10n().trackFallbackLabel(fallbackId),
      );

  /// The track in use, from `aid` or `sid`. The track stream reports only
  /// "auto" when the engine chose, and misses files added by the user.
  Future<String?> _activeTrackId(String property, String? reported) async {
    try {
      final id = await playerService.getProperty(property);
      if (id != null && id.isNotEmpty && id != 'auto') return id;
    } catch (_) {
      // Fall back to the reported track.
    }
    return reported;
  }

  Future<void> cycleAudioTrack() async {
    final l10n = this.l10n();
    final tracks = player.currentTracks;
    if (tracks == null || tracks.audio.length <= 1) return;
    final list = tracks.audio
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList(growable: false);
    if (!TrackCyclePolicy.canCycle(selectableCount: list.length)) return;
    final startGeneration = playback.loadGeneration;
    final current = await _activeTrackId(
      'aid',
      player.currentTrackSelection?.audio.id,
    );
    if (!_selectionContextCurrent(startGeneration)) return;
    final idx = list.indexWhere((t) => t.id == current);
    final next =
        list[TrackCyclePolicy.nextIndex(
          currentIndex: idx,
          listLength: list.length,
        )];
    final generation = await _disableMixForManualTrackSelection();
    if (generation == null || !_selectionContextCurrent(generation)) return;
    final ok = await playerService.setAudioTrack(next);
    if (!ok || !_selectionContextCurrent(generation)) return;
    showOsd(l10n.osdAudioTrack(trackLabel(next.title, next.language, next.id)));
  }

  Future<void> cycleSubtitleTrack() async {
    final l10n = this.l10n();
    final tracks = player.currentTracks;
    if (tracks == null) return;
    final list = [
      SubtitleTrack.no(),
      ...tracks.subtitle.where((t) => t.id != 'auto' && t.id != 'no'),
    ];
    if (list.length <= 1) return;
    final generation = playback.loadGeneration;
    final current = await _activeTrackId(
      'sid',
      player.currentTrackSelection?.subtitle.id,
    );
    if (!_selectionContextCurrent(generation)) return;
    final idx = list.indexWhere((t) => t.id == current);
    final next =
        list[TrackCyclePolicy.nextIndex(
          currentIndex: idx,
          listLength: list.length,
        )];
    final ok = await playerService.setSubtitleTrack(next);
    if (!ok) return;
    _rememberSubtitle(next.id);
    player.subtitlesVisible = next.id != 'no';
    showOsd(
      next.id == 'no'
          ? l10n.osdSubtitlesOff
          : l10n.osdSubtitlesTrack(
              trackLabel(next.title, next.language, next.id),
            ),
    );
  }

  /// Keeps the id of the last real subtitle track so toggling back restores it.
  void _rememberSubtitle(String? id) {
    if (id == null || id == 'no' || id == 'auto') return;
    _rememberedSubtitleId = id;
  }

  Future<void> toggleSubtitleVisibility() async {
    final l10n = this.l10n();
    final tracks = player.currentTracks;
    if (tracks == null) return;
    final generation = playback.loadGeneration;
    final current = await _activeTrackId(
      'sid',
      player.currentTrackSelection?.subtitle.id,
    );
    if (!_selectionContextCurrent(generation)) return;
    // The engine may have chosen again for this file, so its answer goes first.
    final shown = current == null || current == 'auto'
        ? player.subtitlesVisible
        : current != 'no';
    if (shown) {
      _rememberSubtitle(current);
      final ok = await playerService.setSubtitleTrack(SubtitleTrack.no());
      if (!ok) return;
      player.subtitlesVisible = false;
      showOsd(l10n.osdSubtitlesOff);
    } else if (!tracks.subtitle.any((t) => t.id != 'auto' && t.id != 'no')) {
      showOsd(l10n.osdSubtitlesOff);
    } else {
      final candidate = _subtitleToRestore(tracks.subtitle);
      final ok = await playerService.setSubtitleTrack(candidate);
      if (!ok) return;
      player.subtitlesVisible = true;
      showOsd(
        l10n.osdSubtitlesTrack(
          trackLabel(candidate.title, candidate.language, candidate.id),
        ),
      );
    }
  }

  Future<AudioTrackPickerRequest?> audioPickerRequest() async {
    final tracks = player.currentTracks;
    if (tracks == null || isDisposed()) return null;
    final generation = playback.loadGeneration;
    if (!playback.isLoadCurrent(generation)) return null;
    final list = List<AudioTrack>.unmodifiable(
      tracks.audio.where((t) => t.id != 'auto' && t.id != 'no'),
    );
    final current = await _activeTrackId(
      'aid',
      player.currentTrackSelection?.audio.id,
    );
    if (!_selectionContextCurrent(generation)) return null;
    return (tracks: list, currentId: current, loadGeneration: generation);
  }

  Future<void> selectAudioTrackFromPicker(
    AudioTrack selected, {
    required int loadGeneration,
  }) async {
    if (!_selectionContextCurrent(loadGeneration)) return;
    final generation = await _disableMixForManualTrackSelection(
      loadGeneration: loadGeneration,
    );
    if (generation == null || !_selectionContextCurrent(generation)) return;
    final ok = await playerService.setAudioTrack(selected);
    if (!_selectionContextCurrent(generation)) return;
    if (!ok) {
      showMessage(l10n().snackPlaybackOperationFailed(selected.id));
    }
  }

  Future<SubtitleTrackPickerRequest?> subtitlePickerRequest() async {
    final tracks = player.currentTracks;
    if (tracks == null || isDisposed()) return null;
    final generation = playback.loadGeneration;
    if (!playback.isLoadCurrent(generation)) return null;
    final list = List<SubtitleTrack>.unmodifiable([
      SubtitleTrack.no(),
      ...tracks.subtitle.where((t) => t.id != 'auto' && t.id != 'no'),
    ]);
    final current = await _activeTrackId(
      'sid',
      player.currentTrackSelection?.subtitle.id,
    );
    if (!_selectionContextCurrent(generation)) return null;
    return (tracks: list, currentId: current, loadGeneration: generation);
  }

  Future<void> selectSubtitleTrackFromPicker(
    SubtitleTrack selected, {
    required int loadGeneration,
  }) async {
    if (!_selectionContextCurrent(loadGeneration)) return;
    final ok = await playerService.setSubtitleTrack(selected);
    if (!ok || !_selectionContextCurrent(loadGeneration)) return;
    _rememberSubtitle(selected.id);
    player.subtitlesVisible = selected.id != 'no';
  }

  Future<ChapterPickerRequest?> chapterPickerRequest() async {
    final generation = playback.loadGeneration;
    if (!_selectionContextCurrent(generation)) return null;
    if (player.chapters.isEmpty) {
      await refreshChapters(gen: generation);
      if (!_selectionContextCurrent(generation)) return null;
    }
    final chapters = List<ChapterInfo>.unmodifiable(player.chapters);
    if (chapters.isEmpty) return null;
    return (chapters: chapters, loadGeneration: generation);
  }

  /// Runs the native attachment inside the playback load queue. Source loads
  /// cannot switch the engine during `_addTrack`'s track-count probe, and a
  /// source load queued first invalidates the generation before this runs.
  Future<bool?> _enqueueExternalAttachment(
    int generation,
    Future<bool> Function() attach,
  ) async {
    Object? error;
    var ran = false;
    var attached = false;
    await playback.loadQueue.enqueue(
      () async {
        if (!_selectionContextCurrent(generation)) return;
        ran = true;
        attached = await attach();
      },
      onError: (e, st) {
        error = e;
      },
    );
    if (error != null) throw error!;
    if (!ran || !_selectionContextCurrent(generation)) return null;
    return attached;
  }

  Future<void> pickExternalAudio() async {
    final generation = playback.loadGeneration;
    if (!_selectionContextCurrent(generation)) return;
    final l10n = this.l10n();
    try {
      final path = await pickers.pickExternalAudioFile();
      if (path == null || !_selectionContextCurrent(generation)) return;
      await captureBookmark(path);
      if (!_selectionContextCurrent(generation)) return;
      final attached = await _enqueueExternalAttachment(
        generation,
        () => playerService.addExternalAudio(
          path,
          allowUnc: SourceOrigin.fileDialog.allowsUnc,
        ),
      );
      if (attached == null || !_selectionContextCurrent(generation)) return;
      showOsd(
        attached ? l10n.osdExternalAudioLoaded : l10n.osdExternalAudioFailed,
      );
      if (attached) {
        cacheTracksForCurrentLoad(playerService.currentTracks);
        update(() {});
      } else {
        showMessage(l10n.osdExternalAudioFailed);
      }
    } catch (e) {
      log(
        'external_audio_pick_failed',
        message: e.toString(),
        severity: DebugSeverity.warn,
      );
      if (_selectionContextCurrent(generation)) {
        showOsd(l10n.osdExternalAudioFailed);
        showMessage(l10n.osdExternalAudioFailed);
      }
    }
  }

  Future<void> pickExternalSubtitle() async {
    final generation = playback.loadGeneration;
    if (!_selectionContextCurrent(generation)) return;
    final l10n = this.l10n();
    try {
      final path = await pickers.pickExternalSubtitleFile();
      if (path == null || !_selectionContextCurrent(generation)) return;
      await captureBookmark(path);
      if (!_selectionContextCurrent(generation)) return;
      final attached = await _enqueueExternalAttachment(
        generation,
        () => playerService.addExternalSubtitle(
          path,
          allowUnc: SourceOrigin.fileDialog.allowsUnc,
        ),
      );
      if (attached == null || !_selectionContextCurrent(generation)) return;
      showOsd(
        attached
            ? l10n.osdExternalSubtitleLoaded
            : l10n.osdExternalSubtitleFailed,
      );
      if (attached) {
        cacheTracksForCurrentLoad(playerService.currentTracks);
        update(() {});
      } else {
        showMessage(l10n.osdExternalSubtitleFailed);
      }
    } catch (e) {
      log(
        'external_subtitle_pick_failed',
        message: e.toString(),
        severity: DebugSeverity.warn,
      );
      if (_selectionContextCurrent(generation)) {
        showOsd(l10n.osdExternalSubtitleFailed);
        showMessage(l10n.osdExternalSubtitleFailed);
      }
    }
  }

  Future<void> refreshChaptersIfNeeded({int? gen}) async {
    if (gen != null && !playback.isLoadCurrent(gen)) return;
    final countRaw = await playerService.getProperty('chapter-list/count');
    final count = int.tryParse(countRaw ?? '') ?? 0;
    if (gen != null && !playback.isLoadCurrent(gen)) return;
    if (!playback.chapterGate.shouldRefresh(
      path: player.currentFile,
      chapterCount: count,
    )) {
      return;
    }
    await refreshChapters(expectedCount: count, gen: gen);
    if (!isMounted() || isDisposed()) return;
    if (gen != null && !playback.isLoadCurrent(gen)) return;
    playback.chapterGate.markFetched(
      path: player.currentFile,
      chapterCount: count,
    );
  }

  Future<void> refreshChapters({int? expectedCount, int? gen}) async {
    if (gen != null && !playback.isLoadCurrent(gen)) return;
    final l10n = this.l10n();
    final list = await ChapterListLoader.load(
      readProperty: playerService.getProperty,
      expectedCount: expectedCount,
      fallbackTitle: (i) => l10n.chapterFallbackLabel(i + 1),
    );
    if (!isMounted() || (gen != null && !playback.isLoadCurrent(gen))) return;
    update(() => player.chapters = list);
  }

  Future<void> stepChapter(int delta) async {
    final l10n = this.l10n();
    if (player.chapters.isEmpty) {
      await refreshChapters();
    }
    if (player.chapters.isEmpty) return;
    final current = await playerService.getProperty('chapter');
    final idx = int.tryParse(current ?? '') ?? 0;
    final next = ChapterNavigationPolicy.stepIndex(
      currentIndex: idx,
      delta: delta,
      chapterCount: player.chapters.length,
    );
    if (ChapterNavigationPolicy.isBlockedStep(
      currentIndex: idx,
      next: next,
      delta: delta,
    )) {
      return;
    }
    final ok = await playerService.setChapter(next);
    // The chapter list can shrink while the seek is in flight.
    if (!ok || next >= player.chapters.length) return;
    showOsd(l10n.osdChapter(player.chapters[next].title));
  }

  Future<void> jumpToChapter(int index, {required int loadGeneration}) async {
    if (!_selectionContextCurrent(loadGeneration)) return;
    await playerService.setChapter(index);
  }

  void cacheTracksForCurrentLoad(
    Tracks tracks, {
    bool refreshChapters = false,
    int? gen,
  }) {
    if (gen != null && !playback.isLoadCurrent(gen)) return;
    final result = player.cacheTracksForLoad(
      tracks,
      mixLoadState: _mixLoadState,
      multiAudioMixEnabled: settings.multiAudioMix,
      refreshChapters: refreshChapters,
    );
    if (result.audioOnlyChanged) {
      update(() {});
      syncIdleInhibit();
      unawaited(applyMergedAudioFilters(gen: gen));
    }
    if (result.refreshChapters) {
      unawaited(refreshChaptersIfNeeded(gen: gen));
    }
    if (result.shouldRefreshMix) {
      unawaited(applyMultiAudioMix(gen: gen));
    }
  }

  Future<void> applyEqualizer() async {
    await applyMergedAudioFilters();
  }

  /// Builds and applies the EQ af chain.
  Future<void> applyMergedAudioFilters({int? gen}) async {
    if (gen != null && !playback.isLoadCurrent(gen)) return;
    final result = await audioSession.applyMergedAudioFilters();
    if (gen != null && !playback.isLoadCurrent(gen)) return;
    if (result.failed) {
      log(
        'audio_filter_apply_failed',
        detailsBuilder: () => {'chain': result.appliedChain},
        severity: DebugSeverity.warn,
      );
    }
  }

  void toggleEqualizer() {
    final wantEnabled = !settings.eqEnabled;
    settings.eqEnabled = wantEnabled;
    unawaited(() async {
      final result = await audioSession.applyMergedAudioFilters();
      if (!isMounted() || isDisposed()) return;
      final l10n = this.l10n();
      if (result.failed) {
        settings.eqEnabled = !wantEnabled;
        showOsd(l10n.osdEqualizer(l10n.osdStateOff));
        showMessage(l10n.snackPlaybackOperationFailed('equalizer'));
        return;
      }
      showOsd(
        l10n.osdEqualizer(wantEnabled ? l10n.osdStateOn : l10n.osdStateOff),
      );
    }());
  }

  /// Applies or clears the multi-audio `lavfi-complex` graph.
  ///
  /// Returns `true` when the requested state was applied (including a clean
  /// disable). Returns `false` when enable was requested but failed; in that
  /// case the Experimental mix toggle is turned back off and the user gets
  /// OSD + snackbar feedback.
  Future<bool> applyMultiAudioMix({bool announce = false, int? gen}) async {
    if (gen != null && !playback.isLoadCurrent(gen)) return true;
    final l10n = this.l10n();
    final tracks = player.currentTracks;
    // No open media yet; keep the preference for the next multi-track file.
    if (tracks == null) return true;
    final ids = tracks.audio
        .where((t) => t.id != 'auto' && t.id != 'no')
        .map((t) => t.id)
        .toList(growable: false);
    final shouldMix = settings.multiAudioMix && ids.length >= 2;
    if (!shouldMix) {
      // Always clear the property in case a previous file left a graph.
      await playerService.setProperty('lavfi-complex', '');
      if (gen != null && !playback.isLoadCurrent(gen)) return true;
      if (player.mixActive) {
        player.mixActive = false;
        if (announce) {
          showOsd(l10n.osdAudioMixOff);
        }
      }
      return true;
    }
    // Validate IDs are numeric; mpv's lavfi-complex labels are [aid<N>]
    // where <N> must be the integer track-id reported in track-list.
    final invalid = ids.where((id) => int.tryParse(id) == null).toList();
    if (invalid.isNotEmpty) {
      log(
        'multi_audio_mix_invalid_ids',
        message: 'non-numeric audio track ids: ${invalid.join(',')}',
        severity: DebugSeverity.warn,
      );
      await _revertMultiAudioMixFailure(l10n.osdAudioMixUnsupportedIds);
      return false;
    }
    final videoTrackId = PlaybackMixPolicy.passthroughVideoTrackId(
      videoIds: tracks.video.map((t) => t.id),
      isAlbumArtOrImage: (id) {
        for (final track in tracks.video) {
          if (track.id == id) {
            return track.albumart == true || track.image == true;
          }
        }
        return false;
      },
    );
    final chain = PlaybackMixPolicy.buildLavfiComplex(
      audioIds: ids,
      videoTrackId: videoTrackId,
    );
    log(
      'multi_audio_mix_apply',
      detailsBuilder: () => {
        'track_count': ids.length,
        'track_ids': ids.join(','),
        'chain': chain,
      },
    );
    final ok = await playerService.setProperty('lavfi-complex', chain);
    if (gen != null && !playback.isLoadCurrent(gen)) return true;
    if (ok) {
      final wasActive = player.mixActive;
      player.mixActive = true;
      if (announce || !wasActive) {
        showOsd(l10n.osdAudioMixActive(ids.length));
      }
      return true;
    }
    log('multi_audio_mix_setproperty_failed', severity: DebugSeverity.warn);
    await _revertMultiAudioMixFailure(l10n.osdAudioMixFailed);
    return false;
  }

  Future<void> _revertMultiAudioMixFailure(String message) async {
    player.mixActive = false;
    if (settings.multiAudioMix) {
      settings.multiAudioMix = false;
    }
    await playerService.setProperty('lavfi-complex', '');
    if (!isMounted() || isDisposed()) return;
    showOsd(message);
    showMessage(message);
  }

  /// Reloads the current source for a mix change and returns the generation
  /// started by this reload, or null when another load intervened.
  Future<int?> reloadCurrentForMixChange() async {
    final source = player.currentSource;
    if (source == null) return null;
    if (_mixReloadInFlight) return null;
    _mixReloadInFlight = true;
    final ownGeneration = playback.loadGeneration + 1;
    var ownReload = false;
    try {
      final savedPos = player.position;
      await reloadSourceForMixChange(source);
      ownReload =
          !isDisposed() &&
          isMounted() &&
          playback.loadGeneration == ownGeneration &&
          _sameSource(player.currentSource, source);
      if (ownReload && savedPos > Duration.zero) {
        await Future<void>.delayed(_mixReloadDelay);
        ownReload =
            !isDisposed() &&
            isMounted() &&
            playback.loadGeneration == ownGeneration &&
            _sameSource(player.currentSource, source);
        if (ownReload) {
          unawaited(playerService.seek(savedPos));
        }
      }
    } finally {
      _mixReloadInFlight = false;
    }
    if (!ownReload || !_selectionContextCurrent(ownGeneration)) return null;
    return ownGeneration;
  }

  Future<int?> _disableMixForManualTrackSelection({int? loadGeneration}) async {
    final generation = loadGeneration ?? playback.loadGeneration;
    if (!_selectionContextCurrent(generation)) return null;
    if (!settings.multiAudioMix && !player.mixActive) return generation;
    final wasActive = player.mixActive;
    if (settings.multiAudioMix) {
      settings.multiAudioMix = false;
    }
    await playerService.setProperty('lavfi-complex', '');
    if (!_selectionContextCurrent(generation)) return null;
    player.mixActive = false;
    if (wasActive) {
      final reloadedGeneration = await reloadCurrentForMixChange();
      if (reloadedGeneration == null ||
          !_selectionContextCurrent(reloadedGeneration)) {
        return null;
      }
      return reloadedGeneration;
    }
    return _selectionContextCurrent(generation) ? generation : null;
  }
}
