import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;

import '../models/playable_source.dart';
import '../models/chapter_info.dart';
import 'playback_mix_policy.dart';
import 'player_path_utils.dart';

/// Whether a position stream tick should trigger widget rebuild.
enum PositionUiUpdate { skip, silent, notify }

/// Album-art track metadata change from a [Tracks] update.
class AlbumArtTrackChange {
  const AlbumArtTrackChange({
    required this.hasAlbumArt,
    required this.trackId,
    required this.uiChanged,
  });

  final bool hasAlbumArt;
  final String? trackId;
  final bool uiChanged;
}

/// Result of caching tracks after a successful open.
class TracksCacheResult {
  const TracksCacheResult({
    this.audioOnlyChanged = false,
    this.shouldRefreshMix = false,
    this.refreshChapters = false,
  });

  final bool audioOnlyChanged;
  final bool shouldRefreshMix;
  final bool refreshChapters;
}

/// Observable playback/UI state extracted from [PlayerScreen] for testability.
///
/// Concurrency (load queue, throttles) stays in [PlaybackController].
class PlayerController {
  static const int positionNotifyThresholdMs = 200;

  PlayableSource? currentSource;
  String? get currentFile => currentSource?.value;

  /// The position that the seek bar draws. It changes in steps too small to
  /// see, so only the bar listens to it. Everything else shows whole seconds.
  final ValueNotifier<Duration> seekBarPosition = ValueNotifier(Duration.zero);

  /// The widest seek bar has about this many pixels.
  static const int _seekBarSteps = 2000;

  Duration _position = Duration.zero;
  Duration get position => _position;
  set position(Duration value) {
    _relativeSeekTarget = null;
    _position = value;
    seekBarPosition.value = value;
  }

  /// Where the last relative seek went, until the engine reports it.
  Duration? _relativeSeekTarget;
  DateTime _relativeSeekAt = DateTime(0);

  /// Clears a target that the engine never reports.
  static const Duration _relativeSeekTimeout = Duration(seconds: 1);

  /// The target of a seek by [offset], or null while the duration is unknown.
  /// A held key repeats faster than the engine seeks, so a seek that is still
  /// under way counts as done.
  Duration? relativeSeekTarget(Duration offset) {
    final now = DateTime.now();
    final pending = now.difference(_relativeSeekAt).abs() < _relativeSeekTimeout
        ? _relativeSeekTarget
        : null;
    final target = clampSeekTarget(
      position: pending ?? _position,
      offset: offset,
      duration: duration,
    );
    _relativeSeekTarget = target;
    _relativeSeekAt = now;
    return target;
  }

  Duration duration = Duration.zero;
  bool isPlaying = false;
  double volume = 100.0;
  bool isSeeking = false;

  bool isAudioFile = false;
  bool hasVideoOutput = false;
  bool hasAlbumArtTrack = false;
  String? albumArtTrackId;

  bool mixActive = false;
  String? lastAppliedAfChain;
  bool fileOpenInProgress = false;

  /// True while a URL stream reports buffering. Never true for local files.
  bool isBuffering = false;

  Tracks? currentTracks;
  Track? currentTrackSelection;
  List<ChapterInfo> chapters = const [];
  bool subtitlesVisible = true;

  bool osdVisible = false;
  String? osdTransientMessage;

  String? resumePathInProgress;

  /// Coalesces high-frequency position ticks before UI rebuild.
  PositionUiUpdate onPosition(Duration pos) {
    if (isSeeking) return PositionUiUpdate.skip;
    final target = _relativeSeekTarget;
    if (target != null && (pos - target).abs() < const Duration(seconds: 1)) {
      _relativeSeekTarget = null;
    }
    final dMs = (pos.inMilliseconds - position.inMilliseconds).abs();
    final shouldRender =
        dMs >= positionNotifyThresholdMs ||
        (pos.inSeconds != position.inSeconds);
    _position = pos;
    final moved = (pos - seekBarPosition.value).abs();
    if (shouldRender || moved * _seekBarSteps >= duration) {
      seekBarPosition.value = pos;
    }
    return shouldRender ? PositionUiUpdate.notify : PositionUiUpdate.silent;
  }

  /// Returns true when [isBuffering] changed. Only URL sources buffer.
  bool onBuffering(bool buffering) {
    final next = buffering && (currentSource?.isUrl ?? false);
    if (next == isBuffering) return false;
    isBuffering = next;
    return true;
  }

  /// Returns true when [hasVideoOutput] changed.
  bool onVideoWidth(int? w) {
    final has = w != null && w > 0;
    if (has == hasVideoOutput) return false;
    hasVideoOutput = has;
    return true;
  }

  AlbumArtTrackChange onTracksStream(Tracks tracks) {
    currentTracks = tracks;
    final albumArtTrack = firstEmbeddedAlbumArtTrack(tracks);
    final hasAlbumArt = albumArtTrack != null;
    final nextTrackId = albumArtTrack?.id;
    final trackChanged = nextTrackId != albumArtTrackId;
    final hasArtChanged = hasAlbumArt != hasAlbumArtTrack;
    if (hasArtChanged || trackChanged) {
      hasAlbumArtTrack = hasAlbumArt;
      albumArtTrackId = nextTrackId;
    }
    return AlbumArtTrackChange(
      hasAlbumArt: hasAlbumArt,
      trackId: nextTrackId,
      uiChanged: hasArtChanged || trackChanged,
    );
  }

  void beginSourceLoad(PlayableSource source, String ext) {
    lastAppliedAfChain = null;
    resumePathInProgress = null;
    currentSource = source;
    currentTracks = null;
    currentTrackSelection = null;
    chapters = const [];
    isAudioFile = PlayerPathUtils.isAudioExtension(ext);
    hasVideoOutput = false;
    hasAlbumArtTrack = false;
    albumArtTrackId = null;
    position = Duration.zero;
    duration = Duration.zero;
    isBuffering = false;
    isSeeking = false;
  }

  void clearSourceOnLoadFailure() {
    currentSource = null;
    isBuffering = false;
    isAudioFile = false;
    albumArtTrackId = null;
    resumePathInProgress = null;
  }

  /// Clears loaded media surface state after user presses Stop.
  void clearMediaSurface() {
    currentSource = null;
    isBuffering = false;
    isAudioFile = false;
    hasVideoOutput = false;
    hasAlbumArtTrack = false;
    albumArtTrackId = null;
    position = Duration.zero;
    duration = Duration.zero;
  }

  /// Clamps a relative seek. Returns null when [duration] is unknown.
  static Duration? clampSeekTarget({
    required Duration position,
    required Duration offset,
    required Duration duration,
  }) {
    if (duration.inMilliseconds == 0) return null;
    var target = position + offset;
    if (target < Duration.zero) target = Duration.zero;
    if (target > duration) target = duration;
    return target;
  }

  TracksCacheResult cacheTracksForLoad(
    Tracks tracks, {
    required PlaybackMixLoadState mixLoadState,
    required bool multiAudioMixEnabled,
    bool refreshChapters = false,
  }) {
    currentTracks = tracks;
    final inferred = inferAudioOnlyFromTracks(tracks);
    var audioOnlyChanged = false;
    if (inferred != null && inferred != isAudioFile) {
      isAudioFile = inferred;
      audioOnlyChanged = true;
    }
    mixLoadState.update(
      audioIds: tracks.audio.map((track) => track.id),
      videoIds: tracks.video.map((track) => track.id),
    );
    final shouldRefreshMix =
        multiAudioMixEnabled &&
        mixLoadState.canMix &&
        !mixActive &&
        !fileOpenInProgress;
    return TracksCacheResult(
      audioOnlyChanged: audioOnlyChanged,
      shouldRefreshMix: shouldRefreshMix,
      refreshChapters: refreshChapters,
    );
  }

  static bool? inferAudioOnlyFromTracks(Tracks tracks) {
    final audioTrackCount = tracks.audio
        .where((track) => track.id != 'auto' && track.id != 'no')
        .length;
    if (audioTrackCount == 0) return null;
    final videoTracks = tracks.video.where(
      (track) => track.id != 'auto' && track.id != 'no',
    );
    final hasNonArtVideo = videoTracks.any(
      (track) => track.albumart != true && track.image != true,
    );
    return !hasNonArtVideo;
  }

  static VideoTrack? firstEmbeddedAlbumArtTrack(Tracks tracks) {
    for (final track in tracks.video) {
      final id = track.id.toLowerCase();
      if (id == 'auto' || id == 'no') continue;
      if (track.albumart == true || track.image == true) {
        return track;
      }
    }
    return null;
  }

  static String formatDuration(Duration d) {
    final hours = d.inHours;
    final minutes = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    if (hours > 0) return '$hours:$minutes:$seconds';
    return '$minutes:$seconds';
  }

  /// Untagged title shared by the OSD, window title, audio card and mini-player.
  static String titleFor(PlayableSource source) {
    if (source.isFile) return p.basenameWithoutExtension(source.value);
    return source.displayName;
  }

  String osdTitle() {
    final source = currentSource;
    if (source == null) return '';
    return titleFor(source);
  }

  static String stripOsdTimestamp(String? raw) {
    if (raw == null) return '';
    final i = raw.indexOf('\u2009·\u2009');
    return i == -1 ? raw : raw.substring(0, i);
  }
}
