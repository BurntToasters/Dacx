import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import '../playback/player_path_utils.dart';
import 'player_service.dart';

/// In-memory [IPlayerService] for widget tests without libmpv.
@visibleForTesting
class HeadlessPlayerService implements IPlayerService {
  HeadlessPlayerService() {
    _tracksState = const Tracks(audio: [], video: [], subtitle: []);
  }

  final StreamController<Duration> _positionCtrl =
      StreamController<Duration>.broadcast();
  final StreamController<Duration> _durationCtrl =
      StreamController<Duration>.broadcast();
  final StreamController<bool> _playingCtrl =
      StreamController<bool>.broadcast();
  final StreamController<double> _volumeCtrl =
      StreamController<double>.broadcast();
  final StreamController<bool> _completedCtrl =
      StreamController<bool>.broadcast();
  final StreamController<Tracks> _tracksCtrl =
      StreamController<Tracks>.broadcast();
  final StreamController<Track> _trackCtrl =
      StreamController<Track>.broadcast();
  final StreamController<int?> _videoWidthCtrl =
      StreamController<int?>.broadcast();
  final StreamController<PlayerErrorEvent> _errorCtrl =
      StreamController<PlayerErrorEvent>.broadcast();
  final StreamController<String> _engineErrorCtrl =
      StreamController<String>.broadcast();
  final StreamController<bool> _bufferingCtrl =
      StreamController<bool>.broadcast();

  late Tracks _tracksState;
  final Map<String, String> _properties = {};
  bool _disposed = false;
  bool _isPlaying = false;
  final List<({String path, bool play})> _openCalls = [];
  final List<String> _openAttemptPaths = [];
  int _stopCount = 0;

  /// Value returned for `idle-active`; tests set `yes` to model a failed load.
  @visibleForTesting
  String idleActive = 'no';
  int playPauseInvocations = 0;
  final List<bool> _frameStepCalls = [];
  final List<AudioTrack> _audioTrackCalls = [];
  final List<SubtitleTrack> _subtitleTrackCalls = [];
  final List<({String name, String value})> _propertyCalls = [];
  final List<PlaylistMode> _playlistModeCalls = [];
  Object? _openError;
  final Set<String> _failOpenPaths = <String>{};
  Uint8List? screenshotBytes;
  Duration _openDelay = Duration.zero;
  final Set<String> _failPropertyNames = <String>{};
  bool failAudioTrack = false;
  bool failSubtitleTrack = false;

  @visibleForTesting
  set openError(Object? value) => _openError = value;

  @visibleForTesting
  void failOpenPaths(Iterable<String> paths) {
    _failOpenPaths
      ..clear()
      ..addAll(paths);
  }

  @visibleForTesting
  set screenshotResult(Uint8List? value) => screenshotBytes = value;

  @visibleForTesting
  set openDelay(Duration value) => _openDelay = value;

  /// When set, [setProperty] / external-track adds for these names return false.
  @visibleForTesting
  void failProperties(Iterable<String> names) {
    _failPropertyNames
      ..clear()
      ..addAll(names);
  }

  @override
  bool get isDisposed => _disposed;

  @override
  Stream<Duration> get positionStream => _positionCtrl.stream;

  @override
  Stream<Duration> get durationStream => _durationCtrl.stream;

  @override
  Stream<bool> get playingStream => _playingCtrl.stream;

  @override
  Stream<double> get volumeStream => _volumeCtrl.stream;

  @override
  Stream<bool> get completedStream => _completedCtrl.stream;

  @override
  Stream<Tracks> get tracksStream => _tracksCtrl.stream;

  @override
  Stream<Track> get trackStream => _trackCtrl.stream;

  @override
  Stream<int?> get videoWidthStream => _videoWidthCtrl.stream;

  @override
  Stream<PlayerErrorEvent> get errorStream => _errorCtrl.stream;

  @override
  Stream<String> get engineErrorStream => _engineErrorCtrl.stream;

  @override
  Stream<bool> get bufferingStream => _bufferingCtrl.stream;

  @override
  Tracks get currentTracks => _tracksState;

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
    _openAttemptPaths.add(filePath);
    if (_openError != null) throw _openError!;
    if (_failOpenPaths.contains(filePath)) {
      throw Exception('open failed: $filePath');
    }
    if (_openDelay > Duration.zero) {
      await Future<void>.delayed(_openDelay);
    }
    _openCalls.add((path: filePath, play: play));
    _properties['path'] = filePath;
    if (play) {
      _isPlaying = true;
      _playingCtrl.add(true);
    }
  }

  @visibleForTesting
  List<({String path, bool play})> get openCalls =>
      List.unmodifiable(_openCalls);

  /// Every open attempt in order, including attempts that threw.
  @visibleForTesting
  List<String> get openAttemptPaths => List.unmodifiable(_openAttemptPaths);

  @visibleForTesting
  int get stopCount => _stopCount;

  @override
  Future<void> play() async {
    if (_disposed) return;
    _isPlaying = true;
    _playingCtrl.add(true);
  }

  @override
  Future<void> pause() async {
    if (_disposed) return;
    _isPlaying = false;
    _playingCtrl.add(false);
  }

  @override
  Future<void> playPause() async {
    if (_disposed) return;
    playPauseInvocations++;
    if (_isPlaying) {
      await pause();
    } else {
      await play();
    }
  }

  @override
  Future<void> stop() async {
    if (_disposed) return;
    _stopCount++;
    _isPlaying = false;
    _playingCtrl.add(false);
    _positionCtrl.add(Duration.zero);
  }

  @override
  Future<void> seek(Duration position) async {
    if (_disposed) return;
    _positionCtrl.add(position);
  }

  @override
  Future<bool> stepFrame({required bool forward}) async {
    if (_disposed) return false;
    _frameStepCalls.add(forward);
    return true;
  }

  @visibleForTesting
  List<bool> get frameStepCalls => List.unmodifiable(_frameStepCalls);

  @override
  Future<void> setVolume(double volume) async {
    if (_disposed) return;
    _volumeCtrl.add(volume);
  }

  @override
  Future<void> setRate(double rate) async {}

  @override
  Future<void> setPlaylistMode(PlaylistMode mode) async {
    if (_disposed) return;
    _playlistModeCalls.add(mode);
  }

  @visibleForTesting
  List<PlaylistMode> get playlistModeCalls =>
      List.unmodifiable(_playlistModeCalls);

  @override
  Future<bool> setAudioTrack(AudioTrack track) async {
    if (_disposed) return false;
    _audioTrackCalls.add(track);
    if (failAudioTrack) return false;
    _trackCtrl.add(
      Track(
        audio: track,
        video: const VideoTrack('auto', 'auto', null),
        subtitle: SubtitleTrack.no(),
      ),
    );
    return true;
  }

  @visibleForTesting
  List<AudioTrack> get audioTrackCalls => List.unmodifiable(_audioTrackCalls);

  @override
  Future<void> setVideoTrack(VideoTrack track) async {}

  @override
  Future<bool> setSubtitleTrack(SubtitleTrack track) async {
    if (_disposed) return false;
    _subtitleTrackCalls.add(track);
    if (failSubtitleTrack) return false;
    _trackCtrl.add(
      Track(
        audio: const AudioTrack('auto', 'auto', null),
        video: const VideoTrack('auto', 'auto', null),
        subtitle: track,
      ),
    );
    return true;
  }

  @visibleForTesting
  List<SubtitleTrack> get subtitleTrackCalls =>
      List.unmodifiable(_subtitleTrackCalls);

  @override
  Future<Uint8List?> screenshot({String format = 'image/jpeg'}) async =>
      screenshotBytes;

  @visibleForTesting
  List<({String name, String value})> get propertyCalls =>
      List.unmodifiable(_propertyCalls);

  /// Snapshot of mpv-style properties for desktop E2E/widget assertions.
  @visibleForTesting
  Map<String, String> get properties => Map.unmodifiable(_properties);

  @override
  Future<bool> setProperty(String name, String value) async {
    if (_disposed) return false;
    if (_failPropertyNames.contains(name)) {
      _propertyCalls.add((name: name, value: value));
      return false;
    }
    _properties[name] = value;
    _propertyCalls.add((name: name, value: value));
    return true;
  }

  @override
  Future<String?> getProperty(String name) async {
    if (_disposed) return null;
    if (name == 'idle-active') return idleActive;
    return _properties[name];
  }

  @override
  Future<bool> setAudioFilter(String? chain) => setProperty('af', chain ?? '');

  @override
  Future<bool> setChapter(int index) =>
      setProperty('chapter', index.toString());

  @override
  Future<bool> stepChapter(int delta) async {
    final current = await getProperty('chapter');
    final idx = int.tryParse(current ?? '');
    if (idx == null) return false;
    return setChapter(idx + delta);
  }

  @override
  Future<bool> addExternalAudio(String path, {bool allowUnc = false}) =>
      _addTrack('audio-add', path, allowUnc: allowUnc);

  @override
  Future<bool> addExternalSubtitle(String path, {bool allowUnc = false}) =>
      _addTrack('sub-add', path, allowUnc: allowUnc);

  final Set<String> _failCommandNames = {};
  final List<List<String>> _commandCalls = [];

  @visibleForTesting
  void failCommands(Iterable<String> names) => _failCommandNames.addAll(names);

  @visibleForTesting
  List<List<String>> get commandCalls => List.unmodifiable(_commandCalls);

  Future<bool> _addTrack(
    String command,
    String path, {
    required bool allowUnc,
  }) async {
    if (_disposed ||
        PlayerPathUtils.isUnsafeOpenPath(path, allowUnc: allowUnc)) {
      return false;
    }
    _commandCalls.add([command, path, 'select']);
    return !_failCommandNames.contains(command);
  }

  /// Test helper to push synthetic stream events into listeners.
  @visibleForTesting
  void emitDuration(Duration duration) {
    if (_disposed) return;
    _durationCtrl.add(duration);
  }

  @visibleForTesting
  void emitPlaying(bool playing) {
    if (_disposed) return;
    _isPlaying = playing;
    _playingCtrl.add(playing);
  }

  @visibleForTesting
  void emitPosition(Duration position) {
    if (_disposed) return;
    _positionCtrl.add(position);
  }

  @visibleForTesting
  void emitTracks(Tracks tracks) {
    if (_disposed) return;
    _tracksState = tracks;
    _tracksCtrl.add(tracks);
  }

  @visibleForTesting
  void emitTrack(Track track) {
    if (_disposed) return;
    _trackCtrl.add(track);
  }

  @visibleForTesting
  void emitVideoWidth(int? width) {
    if (_disposed) return;
    _videoWidthCtrl.add(width);
  }

  @visibleForTesting
  void emitCompleted(bool completed) {
    if (_disposed) return;
    _completedCtrl.add(completed);
  }

  @visibleForTesting
  void emitEngineError(String message) {
    if (_disposed) return;
    _engineErrorCtrl.add(message);
  }

  @visibleForTesting
  void emitBuffering(bool buffering) {
    if (_disposed) return;
    _bufferingCtrl.add(buffering);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _engineErrorCtrl.close();
    await _bufferingCtrl.close();
    await _positionCtrl.close();
    await _durationCtrl.close();
    await _playingCtrl.close();
    await _volumeCtrl.close();
    await _completedCtrl.close();
    await _tracksCtrl.close();
    await _trackCtrl.close();
    await _videoWidthCtrl.close();
    await _errorCtrl.close();
  }
}
