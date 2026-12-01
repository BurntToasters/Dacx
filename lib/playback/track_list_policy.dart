import 'package:media_kit/media_kit.dart';

/// Counts real tracks, ignoring media_kit's `auto` and `no` pseudo-tracks.
abstract final class TrackListPolicy {
  static int realAudioCount(Iterable<AudioTrack>? tracks) =>
      _countReal(tracks?.map((track) => track.id));

  static int realSubtitleCount(Iterable<SubtitleTrack>? tracks) =>
      _countReal(tracks?.map((track) => track.id));

  static int realVideoCount(Iterable<VideoTrack>? tracks) =>
      _countReal(tracks?.map((track) => track.id));

  /// The More menu shows Audio track only with two or more real tracks.
  static bool showAudioEntry(Iterable<AudioTrack>? tracks) =>
      realAudioCount(tracks) >= 2;

  /// The More menu shows Subtitle track with one or more real tracks.
  static bool showSubtitleEntry(Iterable<SubtitleTrack>? tracks) =>
      realSubtitleCount(tracks) >= 1;

  static int _countReal(Iterable<String>? ids) {
    if (ids == null) return 0;
    return ids.where((id) => id != 'auto' && id != 'no').length;
  }
}
