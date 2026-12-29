import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint, kDebugMode;
import 'package:media_kit/media_kit.dart';

import '../playback/player_path_utils.dart';
import 'media_reference_guard.dart';

/// Playback API surface used by [PlayerScreen] and related services.
abstract class IPlayerService {
  Stream<Duration> get positionStream;
  Stream<Duration> get durationStream;
  Stream<bool> get playingStream;
  Stream<double> get volumeStream;
  Stream<bool> get completedStream;
  Stream<Tracks> get tracksStream;
  Stream<Track> get trackStream;
  Stream<int?> get videoWidthStream;
  Stream<PlayerErrorEvent> get errorStream;

  /// Engine error text from libmpv (media_kit `player.stream.error`).
  Stream<String> get engineErrorStream;
  Stream<bool> get bufferingStream;

  Tracks get currentTracks;

  Future<void> open(String filePath, {bool play = true, bool allowUnc = false});
  Future<void> play();
  Future<void> pause();
  Future<void> playPause();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<bool> stepFrame({required bool forward});
  Future<void> setVolume(double volume);
  Future<void> setRate(double rate);
  Future<void> setPlaylistMode(PlaylistMode mode);
  Future<void> setVideoTrack(VideoTrack track);
  Future<bool> setAudioTrack(AudioTrack track);
  Future<bool> setSubtitleTrack(SubtitleTrack track);
  Future<Uint8List?> screenshot({String format = 'image/jpeg'});
  Future<bool> setProperty(String name, String value);
  Future<String?> getProperty(String name);
  Future<bool> setAudioFilter(String? chain);
  Future<bool> setChapter(int index);
  Future<bool> addExternalAudio(String path, {bool allowUnc = false});
  Future<bool> addExternalSubtitle(String path, {bool allowUnc = false});
  Future<void> dispose();
}

class PlayerService implements IPlayerService {
  /// libass: the engine draws the subtitles itself. The text overlay that
  /// media_kit uses without it ignores the subtitle settings and cannot show
  /// image subtitles (PGS, VobSub).
  final Player player = Player(
    configuration: const PlayerConfiguration(libass: true),
  );
  final StreamController<PlayerErrorEvent> _errorController =
      StreamController<PlayerErrorEvent>.broadcast();

  late final MediaReferenceGuard _references = MediaReferenceGuard(player);

  bool _disposed = false;

  @override
  Stream<Duration> get positionStream => player.stream.position;
  @override
  Stream<Duration> get durationStream => player.stream.duration;
  @override
  Stream<bool> get playingStream => player.stream.playing;
  @override
  Stream<double> get volumeStream => player.stream.volume;
  @override
  Stream<bool> get completedStream => player.stream.completed;

  /// At the end of a file media_kit resets both to their defaults, although the
  /// file stays loaded and a replay does not list its tracks again. Stop and
  /// open reset them too, but only after the playlist became empty.
  bool get _resetAtEnd =>
      player.state.playlist.medias.isNotEmpty &&
      player.state.tracks == const Tracks();

  @override
  Stream<Tracks> get tracksStream =>
      player.stream.tracks.where((_) => !_resetAtEnd);
  @override
  Stream<Track> get trackStream => player.stream.track.where(
    (track) => track != const Track() || !_resetAtEnd,
  );
  @override
  Stream<int?> get videoWidthStream => player.stream.width;
  @override
  Stream<PlayerErrorEvent> get errorStream => _errorController.stream;
  @override
  Stream<String> get engineErrorStream => player.stream.error;
  @override
  Stream<bool> get bufferingStream => player.stream.buffering;

  @override
  Tracks get currentTracks => player.state.tracks;

  Future<void> _guard(String op, Future<void> Function() body) async {
    if (_disposed) return;
    try {
      await body();
    } catch (e, st) {
      if (!_errorController.isClosed) {
        _errorController.add(PlayerErrorEvent(op, e, st));
      }
    }
  }

  Future<T?> _guardValue<T>(String op, Future<T?> Function() body) async {
    if (_disposed) return null;
    try {
      return await body();
    } catch (e, st) {
      if (!_errorController.isClosed) {
        _errorController.add(PlayerErrorEvent(op, e, st));
      }
      return null;
    }
  }

  Future<bool> _guardBool(String op, Future<void> Function() body) async {
    if (_disposed) return false;
    try {
      await body();
      return true;
    } catch (e, st) {
      if (!_errorController.isClosed) {
        _errorController.add(PlayerErrorEvent(op, e, st));
      }
      return false;
    }
  }

  @override
  Future<void> open(
    String filePath, {
    bool play = true,
    bool allowUnc = false,
  }) async {
    if (_disposed) return;
    if (PlayerPathUtils.isUncPath(filePath) &&
        PlayerPathUtils.isUnsafeOpenPath(filePath, allowUnc: allowUnc)) {
      throw ArgumentError.value(filePath, 'filePath', 'Unsafe network path');
    }
    try {
      // Opening stops the old file anyway. Do it first: the check can take a
      // moment, and a refused file must not leave the old one playing.
      await player.stop();
      if (_disposed) return;
      await _references.prepare(filePath);
      if (_disposed) return;
      await player.open(Media(filePath), play: play);
    } catch (e, st) {
      if (_disposed) return;
      if (!_errorController.isClosed) {
        _errorController.add(PlayerErrorEvent('open', e, st));
      }
      rethrow;
    }
  }

  @override
  Future<void> play() => _guard('play', player.play);

  @override
  Future<void> pause() => _guard('pause', player.pause);

  @override
  Future<void> playPause() => _guard('playPause', player.playOrPause);

  @override
  Future<void> stop() => _guard('stop', player.stop);

  @override
  Future<void> seek(Duration position) =>
      _guard('seek', () => player.seek(position));

  @override
  Future<bool> stepFrame({required bool forward}) async {
    return await _guardValue<bool>('stepFrame', () async {
          final platform = player.platform;
          if (platform is NativePlayer) {
            await platform.command([
              forward ? 'frame-step' : 'frame-back-step',
            ]);
            return true;
          }
          return false;
        }) ??
        false;
  }

  @override
  Future<void> setVolume(double volume) =>
      _guard('setVolume', () => player.setVolume(volume));

  @override
  Future<void> setRate(double rate) =>
      _guard('setRate', () => player.setRate(rate));

  @override
  Future<void> setPlaylistMode(PlaylistMode mode) =>
      _guard('setPlaylistMode', () => player.setPlaylistMode(mode));

  @override
  Future<void> setVideoTrack(VideoTrack track) =>
      _guard('setVideoTrack', () => player.setVideoTrack(track));

  @override
  Future<bool> setAudioTrack(AudioTrack track) =>
      _guardBool('setAudioTrack', () => player.setAudioTrack(track));

  @override
  Future<bool> setSubtitleTrack(SubtitleTrack track) =>
      _guardBool('setSubtitleTrack', () => player.setSubtitleTrack(track));

  @override
  Future<Uint8List?> screenshot({String format = 'image/jpeg'}) =>
      _guardValue<Uint8List>(
        'screenshot',
        () => player.screenshot(format: format),
      );

  /// Sets a libmpv property by name. Returns true on success.
  @override
  Future<bool> setProperty(String name, String value) async {
    return await _guardValue<bool>('setProperty:$name', () async {
          final platform = player.platform;
          if (platform is NativePlayer) {
            await platform.setProperty(name, value);
            if (_shouldVerifySetProperty(name)) {
              final actual = (await platform.getProperty(name)).trim();
              return actual == value.trim();
            }
            return true;
          }
          return false;
        }) ??
        false;
  }

  bool _shouldVerifySetProperty(String name) {
    switch (name) {
      case 'chapter':
      case 'hwdec':
      case 'lavfi-complex':
        return true;
      default:
        return false;
    }
  }

  @override
  Future<String?> getProperty(String name) async {
    return _guardValue<String>('getProperty:$name', () async {
      final platform = player.platform;
      if (platform is NativePlayer) {
        return platform.getProperty(name);
      }
      return null;
    });
  }

  /// Applies an audio filter chain (mpv `--af`).
  @override
  Future<bool> setAudioFilter(String? chain) => setProperty('af', chain ?? '');

  @override
  Future<bool> setChapter(int index) =>
      setProperty('chapter', index.toString());

  @override
  Future<bool> addExternalAudio(String path, {bool allowUnc = false}) =>
      _addTrack('audio-add', path, allowUnc: allowUnc);

  @override
  Future<bool> addExternalSubtitle(String path, {bool allowUnc = false}) =>
      _addTrack('sub-add', path, allowUnc: allowUnc);

  Future<bool> _addTrack(
    String command,
    String path, {
    required bool allowUnc,
  }) async {
    if (PlayerPathUtils.isUnsafeOpenPath(path, allowUnc: allowUnc)) {
      return false;
    }
    return await _guardValue<bool>(command, () async {
          final platform = player.platform;
          if (platform is! NativePlayer) return false;
          Future<int> count() async =>
              int.tryParse(
                (await platform.getProperty('track-list/count')).trim(),
              ) ??
              0;
          final before = await count();
          await _references.whileAttaching(
            () => platform.command([command, path, 'select']),
          );
          for (var i = 0; i < 20; i++) {
            if (await count() > before) return true;
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
          return false;
        }) ??
        false;
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    try {
      await player.dispose();
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: player dispose failed: $e');
      }
    } finally {
      await _errorController.close();
    }
  }
}

class PlayerErrorEvent {
  PlayerErrorEvent(this.operation, this.error, this.stackTrace);
  final String operation;
  final Object error;
  final StackTrace stackTrace;

  @override
  String toString() => 'PlayerService($operation): $error';
}
