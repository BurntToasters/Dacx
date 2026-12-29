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

  /// Test clock for MPRIS Seeked detection. Production uses a [Stopwatch].
  @visibleForTesting
  static Duration Function()? debugMprisNow;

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

  /// Tests force the native method-channel bridge on any host so the
  /// Windows/macOS payloads stay covered on Linux CI. False keeps the rule.
  @visibleForTesting
  static bool debugForceNativeBridge = false;

  bool get _useNativeBridge =>
      debugForceNativeBridge || Platform.isWindows || Platform.isMacOS;

  bool get _useMpris => !_useNativeBridge && Platform.isLinux;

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
    if (_useMpris) {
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
          // The probe is asynchronous: the user may have toggled the setting
          // while it ran, so initialize the adapter from the current field
          // rather than the value captured when init() started.
          _mpris = _MprisAdapter(
            name,
            _dispatchCommand,
            debugLog,
            enabled: _enabled,
          );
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

  bool get _supportedPlatform => _useNativeBridge || Platform.isLinux;

  /// `flutter test` hosts have no durable session bus. dbus 0.7 can emit an
  /// unhandled [DBusClosedException] when a signal subscription is cancelled
  /// while the socket closes, so MPRIS is disabled there like the tray.
  static bool get _nativeMediaSessionAvailable =>
      !Platform.environment.containsKey('FLUTTER_TEST');

  Future<void> setEnabled(bool enabled) async {
    _enabled = enabled;
    if (_useMpris) {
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
    if (_useMpris) {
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
    if (_useMpris) {
      _mpris?.applyPosition(position, playing: playing);
      return;
    }
    await _safeInvoke('update', {
      // macOS windows share one Now Playing entry, so each update restores its
      // window's title. On Windows a title republishes the whole display.
      if (!Platform.isWindows) 'title': _lastTitle ?? '',
      'positionMs': position.inMilliseconds,
      'playing': playing,
      'durationMs': _lastDuration.inMilliseconds,
    });
  }

  Future<void> updateLoop(String mode) async {
    if (!_platformAvailable) return;
    if (_useMpris) {
      _mpris?.pushLoop(mode);
      return;
    }
    await _safeInvoke('update', {'loop': mode});
  }

  Future<void> updateShuffle(bool shuffle) async {
    if (!_platformAvailable) return;
    if (_useMpris) {
      _mpris?.pushShuffle(shuffle);
      return;
    }
    await _safeInvoke('update', {'shuffle': shuffle});
  }

  Future<void> updateVolume(double volume) async {
    if (!_platformAvailable) return;
    if (_useMpris) {
      _mpris?.pushVolume(volume);
      return;
    }
    await _safeInvoke('update', {'volume': volume});
  }

  Future<void> updateRate(double rate) async {
    if (!_platformAvailable) return;
    if (_useMpris) {
      _mpris?.pushRate(rate);
      return;
    }
    await _safeInvoke('update', {'rate': rate});
  }

  Future<void> clear() async {
    if (!_platformAvailable) return;
    _lastTitle = null;
    _lastDuration = Duration.zero;
    if (_useMpris) {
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
    // Desktop media controls can stay registered while the integration is
    // disabled (for example to keep the MPRIS name stable). Gate every source
    // here as well as in the adapter so native bridges and late MPRIS calls
    // cannot act on a disabled session.
    if (!_enabled || _disposed || _commandsCtrl.isClosed) return;
    _commandsCtrl.add(command);
  }

  /// Delivers a command through the same gate as the platform/MPRIS inbound
  /// paths. Used by the E2E suite to exercise disabled startup and live
  /// disable/re-enable on every host platform.
  @visibleForTesting
  void dispatchIncomingCommandForTesting(MediaSessionCommand command) {
    _dispatchCommand(command);
  }

  /// Starts the Linux adapter under `flutter test`, where [init] skips MPRIS
  /// because the host has no durable session bus.
  @visibleForTesting
  void debugStartMprisAdapter({required bool enabled}) {
    _enabled = enabled;
    _platformAvailable = true;
    runZonedGuarded(
      () {
        _mpris = _MprisAdapter(
          mprisBaseName,
          _dispatchCommand,
          debugLog,
          enabled: enabled,
        );
      },
      (e, st) {
        debugLog.log(
          category: DebugLogCategory.system,
          event: 'media_session_mpris_init_failed',
          message: e.toString(),
          severity: DebugSeverity.warn,
        );
      },
    );
  }

  @visibleForTesting
  DBusObject? get debugMprisObject => _mpris;
}

class MediaSessionCommand {
  const MediaSessionCommand(this.action, this.positionMs, {this.value});
  final String action;
  final int? positionMs;
  final double? value;
}

/// Gate for every inbound Linux MPRIS command.
///
/// MPRIS keeps its D-Bus name registered while media-session integration is
/// disabled, so the adapter must drop commands locally instead of forwarding
/// them to playback. Kept public and separate from the D-Bus object so the
/// disabled/re-enabled behavior is testable without a session bus.
class MprisCommandGate {
  MprisCommandGate({
    required bool enabled,
    required this.dispatch,
    required this.log,
  }) : _enabled = enabled;

  final void Function(MediaSessionCommand command) dispatch;
  final DebugLogService log;

  bool _enabled;

  bool get enabled => _enabled;

  void setEnabled(bool value) {
    _enabled = value;
  }

  void play() => _send(const MediaSessionCommand('play', null));

  void pause() => _send(const MediaSessionCommand('pause', null));

  void playPause() => _send(const MediaSessionCommand('toggle', null));

  void next() => _send(const MediaSessionCommand('next', null));

  void previous() => _send(const MediaSessionCommand('previous', null));

  void stop() => _send(const MediaSessionCommand('stop', null));

  void raise() => _send(const MediaSessionCommand('raise', null));

  void quit() => _send(const MediaSessionCommand('quit', null));

  void seekRelative(int offsetMicros) =>
      _send(MediaSessionCommand('seek_relative', offsetMicros ~/ 1000));

  void setPosition({
    required String trackId,
    required String currentTrackId,
    required int positionMicros,
  }) {
    if (!_enabled) return;
    if (!MprisSetPositionPolicy.shouldSeek(
      requestedTrackId: trackId,
      currentTrackId: currentTrackId,
    )) {
      return;
    }
    _send(MediaSessionCommand('seek', positionMicros ~/ 1000));
  }

  void loopStatus(String mode) {
    if (!_enabled) return;
    log.log(
      category: DebugLogCategory.system,
      event: 'mpris_loop_status_request',
      message: mode,
      severity: DebugSeverity.info,
    );
    _send(MediaSessionCommand('loop', null, value: _loopModeValue(mode)));
  }

  void shuffle(bool value) {
    if (!_enabled) return;
    log.log(
      category: DebugLogCategory.system,
      event: 'mpris_shuffle_request',
      message: value.toString(),
      severity: DebugSeverity.info,
    );
    _send(MediaSessionCommand('shuffle', null, value: value ? 1.0 : 0.0));
  }

  void volume(double value) =>
      _send(MediaSessionCommand('volume', null, value: value));

  void playbackRate(double value) =>
      _send(MediaSessionCommand('rate', null, value: value));

  void _send(MediaSessionCommand command) {
    if (!_enabled) return;
    dispatch(command);
  }

  static double _loopModeValue(String mode) => switch (mode) {
    'single' => 1.0,
    'loop' => 2.0,
    _ => 0.0,
  };
}

/// Whether an MPRIS position sample is a seek rather than playback.
///
/// Expected position is the last sample plus elapsed time times rate while
/// playing, or the last sample while paused. A difference of more than about
/// 1 s is a seek. The first sample after [reset] is never a seek.
class MprisSeekedPolicy {
  static const threshold = Duration(seconds: 1);

  Duration? _lastPosition;
  Duration? _lastAt;
  bool _playing = false;
  double _rate = 1;
  bool _seen = false;

  void reset() {
    _lastPosition = null;
    _lastAt = null;
    _playing = false;
    _seen = false;
  }

  void noteRate(double rate, Duration now) {
    if (_seen) {
      _lastPosition = _expected(now);
      _lastAt = now;
    }
    _rate = rate;
  }

  bool shouldEmitSeeked({
    required Duration position,
    required bool playing,
    required Duration now,
  }) {
    if (!_seen) {
      _store(position, playing, now);
      return false;
    }
    final delta = position - _expected(now);
    final seeked = delta.abs() > threshold;
    _store(position, playing, now);
    return seeked;
  }

  Duration _expected(Duration now) {
    final last = _lastPosition!;
    if (!_playing) return last;
    var elapsed = now - _lastAt!;
    if (elapsed.isNegative) elapsed = Duration.zero;
    return last +
        Duration(microseconds: (elapsed.inMicroseconds * _rate).round());
  }

  void _store(Duration position, bool playing, Duration now) {
    _lastPosition = position;
    _playing = playing;
    _lastAt = now;
    _seen = true;
  }
}

/// Linux MPRIS adapter built atop `anni_mpris_service`.
class _MprisAdapter extends MPRISService {
  _MprisAdapter(
    super.name,
    void Function(MediaSessionCommand) dispatch,
    DebugLogService log, {
    required bool enabled,
  }) : _gate = MprisCommandGate(enabled: enabled, dispatch: dispatch, log: log),
       super(
         identity: 'Dacx',
         desktopEntry: IdleInhibitService.mprisDesktopEntry(),
         emitSeekedSignal: false,
         canPlay: false,
         canPause: false,
         canGoNext: false,
         canGoPrevious: false,
         canSeek: false,
         canRaise: true,
         canQuit: true,
         supportLoopStatus: true,
         supportShuffle: true,
       );

  final MprisCommandGate _gate;
  final MprisSeekedPolicy _seek = MprisSeekedPolicy();
  final Stopwatch _clock = Stopwatch()..start();
  String? _trackId;

  Duration _now() =>
      MediaSessionService.debugMprisNow?.call() ?? _clock.elapsed;

  void _setTransportCaps(bool value) {
    canPlay = value;
    canPause = value;
    canSeek = value;
    canGoNext = value;
    canGoPrevious = value;
  }

  void setEnabled(bool v) {
    _gate.setEnabled(v);
    if (!v) {
      _seek.reset();
      _setTransportCaps(false);
    }
  }

  void updateMetadata({
    required String title,
    String? artist,
    String? album,
    Duration? duration,
    String? artUri,
    String? trackIdentity,
  }) {
    if (!_gate.enabled) return;
    final key = (trackIdentity ?? title).hashCode.toUnsigned(31);
    final id = '/run/rosie/dacx/track/$key';
    if (id != _trackId) {
      _trackId = id;
      _seek.reset();
    }
    metadata = Metadata(
      trackId: id,
      trackTitle: title,
      trackArtist: artist == null ? null : <String>[artist],
      albumName: album,
      trackLength: duration,
      artUrl: artUri,
    );
    _setTransportCaps(true);
  }

  void applyPosition(Duration position, {required bool playing}) {
    if (!_gate.enabled) return;
    final seeked = _seek.shouldEmitSeeked(
      position: position,
      playing: playing,
      now: _now(),
    );
    playbackStatus = playing ? PlaybackStatus.playing : PlaybackStatus.paused;
    updatePosition(position, forceEmitSeeked: seeked);
  }

  void clear() {
    _trackId = null;
    _seek.reset();
    metadata = Metadata(
      trackId: '/org/mpris/MediaPlayer2/TrackList/NoTrack',
      trackTitle: '',
    );
    playbackStatus = PlaybackStatus.stopped;
    _setTransportCaps(false);
  }

  @override
  Future<void> onPlay() async => _gate.play();
  @override
  Future<void> onPause() async => _gate.pause();
  @override
  Future<void> onPlayPause() async => _gate.playPause();
  @override
  Future<void> onNext() async => _gate.next();
  @override
  Future<void> onPrevious() async => _gate.previous();
  @override
  Future<void> onStop() async => _gate.stop();
  @override
  Future<void> onRaise() async => _gate.raise();
  @override
  Future<void> onQuit() async => _gate.quit();
  @override
  Future<void> onSeek(int offset) async => _gate.seekRelative(offset);
  @override
  Future<void> onSetPosition(String trackId, int position) async {
    _gate.setPosition(
      trackId: trackId,
      currentTrackId: metadata.trackId,
      positionMicros: position,
    );
  }

  @override
  Future<void> onLoopStatus(LoopStatus loopStatus) async {
    final mode = switch (loopStatus) {
      LoopStatus.none => 'none',
      LoopStatus.track => 'single',
      LoopStatus.playlist => 'loop',
    };
    _gate.loopStatus(mode);
  }

  @override
  Future<void> onShuffle(bool shuffle) async => _gate.shuffle(shuffle);

  @override
  Future<void> onVolume(double volume) async => _gate.volume(volume);

  @override
  Future<void> onPlaybackRate(double rate) async => _gate.playbackRate(rate);

  void pushLoop(String mode) {
    if (!_gate.enabled) return;
    loopStatus = switch (mode) {
      'single' => LoopStatus.track,
      'loop' => LoopStatus.playlist,
      _ => LoopStatus.none,
    };
  }

  void pushShuffle(bool v) {
    if (!_gate.enabled) return;
    shuffle = v;
  }

  void pushVolume(double v) {
    if (!_gate.enabled) return;
    volume = v.clamp(0.0, 1.0);
  }

  void pushRate(double r) {
    if (!_gate.enabled) return;
    _seek.noteRate(r, _now());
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
