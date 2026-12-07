import 'dart:async';
import 'dart:io';

import 'package:anni_mpris_service/anni_mpris_service.dart';
import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../playback/playback_speed_policy.dart';

import 'debug_log_service.dart';
import 'idle_inhibit_service.dart';
import '../playback/mpris_set_position_policy.dart';

/// Cross-platform media-session bridge.
///
/// On Linux this uses [MPRISService] (pure-Dart D-Bus) directly. On Windows
/// and macOS a [MethodChannel] forwards to native handlers in the runners
/// (C++/WinRT SMTC on Windows, Swift `MPNowPlayingInfoCenter` on macOS).
/// When the platform-side handler isn't registered, all calls degrade to
/// no-ops with a single debug log.
///
/// Channel: `run.rosie.dacx/media_session`
/// Methods (Dart -> platform):
///   - `update`  args: { title, artist?, album?, durationMs?, positionMs?,
///                       playing?, artUri?, loop?, shuffle?, volume?, rate? }
///   - `clear`   args: {}
///   - `setEnabled` args: { enabled }
/// Methods (platform -> Dart) via `setMethodCallHandler`:
///   - `command` args: { action: play|pause|toggle|next|previous|stop|seek|
///                               loop|shuffle|volume|rate,
///                       positionMs?, value? }
class MediaSessionService {
  MediaSessionService({required this.debugLog});

  final DebugLogService debugLog;

  static const mprisBaseName = 'dacx';

  @visibleForTesting
  static String mprisPlayerName({
    required bool baseNameTaken,
    required int pid,
  }) => baseNameTaken ? '$mprisBaseName.instance$pid' : mprisBaseName;

  Timer? _mprisProbeTimeout;
  Completer<bool>? _mprisProbeCompleter;
  bool _disposed = false;

  Future<bool> _mprisBaseNameTaken() async {
    DBusClient? client;
    final completer = Completer<bool>();
    final timeout = Timer(const Duration(seconds: 2), () {
      if (!completer.isCompleted) completer.complete(false);
    });
    _mprisProbeTimeout = timeout;
    _mprisProbeCompleter = completer;
    try {
      client = DBusClient.session();
      unawaited(
        client
            .nameHasOwner('org.mpris.MediaPlayer2.$mprisBaseName')
            .then(
              (taken) {
                if (!completer.isCompleted) completer.complete(taken);
              },
              onError: (Object _) {
                if (!completer.isCompleted) completer.complete(false);
              },
            ),
      );
      return await completer.future;
    } catch (_) {
      return false;
    } finally {
      timeout.cancel();
      if (identical(_mprisProbeTimeout, timeout)) _mprisProbeTimeout = null;
      if (identical(_mprisProbeCompleter, completer)) {
        _mprisProbeCompleter = null;
      }
      unawaited(
        client?.close().catchError((Object e) {
          debugLog.log(
            category: DebugLogCategory.system,
            event: 'mpris_probe_client_close_failed',
            message: e.toString(),
            severity: DebugSeverity.warn,
          );
        }),
      );
    }
  }

  static const _channel = MethodChannel('run.rosie.dacx/media_session');

  bool _enabled = false;
  bool _platformAvailable = true;
  String? _lastTitle;
  Duration _lastDuration = Duration.zero;

  _MprisAdapter? _mpris;

  final StreamController<MediaSessionCommand> _commandsCtrl =
      StreamController<MediaSessionCommand>.broadcast();

  Stream<MediaSessionCommand> get commands => _commandsCtrl.stream;

  Future<void> init({required bool enabled}) async {
    _enabled = enabled;
    if (!_supportedPlatform) {
      _platformAvailable = false;
      return;
    }
    if (Platform.isLinux) {
      if (!_nativeMediaSessionAvailable) {
        _platformAvailable = false;
        return;
      }
      final baseNameTaken =
          await runZonedGuarded(_mprisBaseNameTaken, (e, st) {
            debugLog.log(
              category: DebugLogCategory.system,
              event: 'media_session_mpris_probe_failed',
              message: e.toString(),
              severity: DebugSeverity.warn,
            );
          }) ??
          false;
      if (_disposed) return;
      final name = mprisPlayerName(baseNameTaken: baseNameTaken, pid: pid);
      runZonedGuarded(
        () {
          _mpris = _MprisAdapter(name, _dispatchCommand, debugLog);
        },
        (e, st) {
          _platformAvailable = false;
          debugLog.log(
            category: DebugLogCategory.system,
            event: 'media_session_mpris_init_failed',
            message: e.toString(),
            severity: DebugSeverity.warn,
          );
        },
      );
      return;
    }
    _channel.setMethodCallHandler(_handleNativeCall);
    await _safeInvoke('setEnabled', {'enabled': enabled});
  }

  bool get _supportedPlatform =>
      Platform.isLinux || Platform.isWindows || Platform.isMacOS;

  /// `flutter test` hosts have no durable session bus. dbus 0.7 can emit an
  /// unhandled [DBusClosedException] when a signal subscription is cancelled
  /// while the socket closes, so MPRIS is disabled there like the tray.
  static bool get _nativeMediaSessionAvailable =>
      !Platform.environment.containsKey('FLUTTER_TEST');

  Future<void> setEnabled(bool enabled) async {
    _enabled = enabled;
    if (Platform.isLinux) {
      _mpris?.setEnabled(enabled);
      if (!enabled) await clear();
      return;
    }
    await _safeInvoke('setEnabled', {'enabled': enabled});
    if (!enabled) await clear();
  }

  Future<void> updateMetadata({
    required String title,
    String? artist,
    String? album,
    Duration? duration,
    String? artUri,
    String? trackIdentity,
    bool? isAudio,
  }) async {
    if (!_enabled || !_platformAvailable) return;
    _lastTitle = title;
    if (duration != null) _lastDuration = duration;
    if (Platform.isLinux) {
      _mpris?.updateMetadata(
        title: title,
        artist: artist,
        album: album,
        duration: _lastDuration,
        artUri: artUri,
        trackIdentity: trackIdentity ?? title,
      );
      return;
    }
    final args = <String, Object?>{
      'title': title,
      'artist': artist,
      'album': album,
      'durationMs': _lastDuration.inMilliseconds,
      'artUri': artUri,
      'replace': true,
    };
    if (isAudio != null) {
      args['mediaType'] = isAudio ? 'music' : 'video';
    }
    await _safeInvoke('update', args);
  }

  Future<void> updatePosition(
    Duration position, {
    required bool playing,
  }) async {
    if (!_enabled || !_platformAvailable) return;
    if (Platform.isLinux) {
      _mpris?.applyPosition(position, playing: playing);
      return;
    }
    await _safeInvoke('update', {
      'title': _lastTitle ?? '',
      'positionMs': position.inMilliseconds,
      'playing': playing,
      'durationMs': _lastDuration.inMilliseconds,
    });
  }

  Future<void> updateLoop(String mode) async {
    if (!_platformAvailable) return;
    if (Platform.isLinux) {
      _mpris?.pushLoop(mode);
      return;
    }
    await _safeInvoke('update', {'loop': mode});
  }

  Future<void> updateShuffle(bool shuffle) async {
    if (!_platformAvailable) return;
    if (Platform.isLinux) {
      _mpris?.pushShuffle(shuffle);
      return;
    }
    await _safeInvoke('update', {'shuffle': shuffle});
  }

  Future<void> updateVolume(double volume) async {
    if (!_platformAvailable) return;
    if (Platform.isLinux) {
      _mpris?.pushVolume(volume);
      return;
    }
    await _safeInvoke('update', {'volume': volume});
  }

  Future<void> updateRate(double rate) async {
    if (!_platformAvailable) return;
    if (Platform.isLinux) {
      _mpris?.pushRate(rate);
      return;
    }
    await _safeInvoke('update', {'rate': rate});
  }

  Future<void> clear() async {
    if (!_platformAvailable) return;
    _lastTitle = null;
    _lastDuration = Duration.zero;
    if (Platform.isLinux) {
      _mpris?.clear();
      return;
    }
    await _safeInvoke('clear', const {});
  }

  Future<void> dispose() async {
    _disposed = true;
    _mprisProbeTimeout?.cancel();
    _mprisProbeTimeout = null;
    final probe = _mprisProbeCompleter;
    _mprisProbeCompleter = null;
    if (probe != null && !probe.isCompleted) probe.complete(false);
    final mpris = _mpris;
    // Null out the field before awaiting so concurrent calls (e.g. a final
    // updateMetadata firing during shutdown) don't double-dispose or race
    // against this disposal.
    _mpris = null;
    if (mpris != null) {
      try {
        await mpris.dispose();
      } catch (e) {
        debugLog.log(
          category: DebugLogCategory.system,
          event: 'media_session_mpris_dispose_failed',
          message: e.toString(),
          severity: DebugSeverity.warn,
        );
      }
    }
    await _commandsCtrl.close();
  }

  Future<void> _safeInvoke(String method, Map<String, Object?> args) async {
    if (!_platformAvailable) return;
    try {
      await _channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      _platformAvailable = false;
      debugLog.log(
        category: DebugLogCategory.system,
        event: 'media_session_unavailable',
        message: 'Native media session bridge not registered for this platform',
        severity: DebugSeverity.info,
      );
    } catch (e) {
      debugLog.log(
        category: DebugLogCategory.system,
        event: 'media_session_error',
        message: '$method failed: $e',
        severity: DebugSeverity.warn,
      );
    }
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method != 'command') return null;
    final args = (call.arguments as Map?)?.cast<String, dynamic>() ?? {};
    final action = args['action']?.toString() ?? '';
    final positionMs = (args['positionMs'] as num?)?.toInt();
    final value = (args['value'] as num?)?.toDouble();
    _dispatchCommand(MediaSessionCommand(action, positionMs, value: value));
    return null;
  }

  void _dispatchCommand(MediaSessionCommand command) {
    if (_commandsCtrl.isClosed) return;
    _commandsCtrl.add(command);
  }
}

class MediaSessionCommand {
  const MediaSessionCommand(this.action, this.positionMs, {this.value});
  final String action;
  final int? positionMs;
  final double? value;
}

/// Linux MPRIS adapter built atop `anni_mpris_service`.
class _MprisAdapter extends MPRISService {
  _MprisAdapter(super.name, this._dispatch, this._log)
    : super(
        identity: 'Dacx',
        desktopEntry: IdleInhibitService.mprisDesktopEntry(),
        emitSeekedSignal: false,
        canPlay: true,
        canPause: true,
        canGoNext: true,
        canGoPrevious: true,
        canSeek: true,
        canRaise: true,
        canQuit: true,
        supportLoopStatus: true,
        supportShuffle: true,
      );

  final void Function(MediaSessionCommand) _dispatch;
  final DebugLogService _log;
  bool _enabled = true;

  void setEnabled(bool v) {
    _enabled = v;
  }

  void updateMetadata({
    required String title,
    String? artist,
    String? album,
    Duration? duration,
    String? artUri,
    String? trackIdentity,
  }) {
    if (!_enabled) return;
    final key = (trackIdentity ?? title).hashCode.toUnsigned(31);
    final id = '/run/rosie/dacx/track/$key';
    metadata = Metadata(
      trackId: id,
      trackTitle: title,
      trackArtist: artist == null ? null : <String>[artist],
      albumName: album,
      trackLength: duration,
      artUrl: artUri,
    );
  }

  void applyPosition(Duration position, {required bool playing}) {
    if (!_enabled) return;
    playbackStatus = playing ? PlaybackStatus.playing : PlaybackStatus.paused;
    updatePosition(position);
  }

  void clear() {
    metadata = Metadata(
      trackId: '/org/mpris/MediaPlayer2/TrackList/NoTrack',
      trackTitle: '',
    );
    playbackStatus = PlaybackStatus.stopped;
  }

  @override
  Future<void> onPlay() async =>
      _dispatch(const MediaSessionCommand('play', null));
  @override
  Future<void> onPause() async =>
      _dispatch(const MediaSessionCommand('pause', null));
  @override
  Future<void> onPlayPause() async =>
      _dispatch(const MediaSessionCommand('toggle', null));
  @override
  Future<void> onNext() async =>
      _dispatch(const MediaSessionCommand('next', null));
  @override
  Future<void> onPrevious() async =>
      _dispatch(const MediaSessionCommand('previous', null));
  @override
  Future<void> onStop() async =>
      _dispatch(const MediaSessionCommand('stop', null));
  @override
  Future<void> onRaise() async =>
      _dispatch(const MediaSessionCommand('raise', null));
  @override
  Future<void> onQuit() async =>
      _dispatch(const MediaSessionCommand('quit', null));
  @override
  Future<void> onSeek(int offset) async =>
      _dispatch(MediaSessionCommand('seek_relative', offset ~/ 1000));
  @override
  Future<void> onSetPosition(String trackId, int position) async {
    if (!MprisSetPositionPolicy.shouldSeek(
      requestedTrackId: trackId,
      currentTrackId: metadata.trackId,
    )) {
      return;
    }
    _dispatch(MediaSessionCommand('seek', position ~/ 1000));
  }

  @override
  Future<void> onLoopStatus(LoopStatus loopStatus) async {
    final mode = switch (loopStatus) {
      LoopStatus.none => 'none',
      LoopStatus.track => 'single',
      LoopStatus.playlist => 'loop',
    };
    _log.log(
      category: DebugLogCategory.system,
      event: 'mpris_loop_status_request',
      message: mode,
      severity: DebugSeverity.info,
    );
    _dispatch(MediaSessionCommand('loop', null, value: _loopModeValue(mode)));
  }

  @override
  Future<void> onShuffle(bool shuffle) async {
    _log.log(
      category: DebugLogCategory.system,
      event: 'mpris_shuffle_request',
      message: shuffle.toString(),
      severity: DebugSeverity.info,
    );
    _dispatch(MediaSessionCommand('shuffle', null, value: shuffle ? 1.0 : 0.0));
  }

  @override
  Future<void> onVolume(double volume) async {
    _dispatch(MediaSessionCommand('volume', null, value: volume));
  }

  @override
  Future<void> onPlaybackRate(double rate) async {
    _dispatch(MediaSessionCommand('rate', null, value: rate));
  }

  static double _loopModeValue(String mode) => switch (mode) {
    'single' => 1.0,
    'loop' => 2.0,
    _ => 0.0,
  };

  void pushLoop(String mode) {
    if (!_enabled) return;
    loopStatus = switch (mode) {
      'single' => LoopStatus.track,
      'loop' => LoopStatus.playlist,
      _ => LoopStatus.none,
    };
  }

  void pushShuffle(bool v) {
    if (!_enabled) return;
    shuffle = v;
  }

  void pushVolume(double v) {
    if (!_enabled) return;
    volume = v.clamp(0.0, 1.0);
  }

  void pushRate(double r) {
    if (!_enabled) return;
    playbackRate = r;
  }

  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) {
    if (interface == 'org.mpris.MediaPlayer2.Player' && name == 'MinimumRate') {
      return Future.value(
        DBusGetPropertyResponse(
          const DBusDouble(PlaybackSpeedPolicy.minimumRate),
        ),
      );
    }
    if (interface == 'org.mpris.MediaPlayer2.Player' && name == 'MaximumRate') {
      return Future.value(
        DBusGetPropertyResponse(
          const DBusDouble(PlaybackSpeedPolicy.maximumRate),
        ),
      );
    }
    return super.getProperty(interface, name);
  }
}
