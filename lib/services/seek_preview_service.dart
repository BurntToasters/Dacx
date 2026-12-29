import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../playback/seek_preview_utils.dart';
import 'hardware_acceleration_service.dart';
import 'media_reference_guard.dart';

/// Generates thumbnail previews for the seek bar by running a hidden,
/// muted secondary [Player] that we seek to the requested timestamp and
/// screenshot on demand.
class SeekPreviewService {
  SeekPreviewService({
    this.hwDec = _automatic,
    @visibleForTesting this._captureForTesting,
    @visibleForTesting this._ensureForTesting,
    @visibleForTesting this._openForTesting,
  });

  static String _automatic() => 'auto';

  /// The current hardware decoding setting.
  final String Function() hwDec;

  final Future<Uint8List?> Function(int key)? _captureForTesting;
  final Future<void> Function()? _ensureForTesting;
  final Future<void> Function(String path)? _openForTesting;

  @visibleForTesting
  void markReadyForTesting(String path) {
    // Treat the test seam like a source change so stale captures and cache
    // entries from the previous path cannot satisfy a request for this one.
    _sourceGeneration++;
    _cancelPendingWork();
    _prefetchQueue.clear();
    _prefetchScheduled.clear();
    _cache.clear();
    _loadedPath = path;
  }

  static const int _quantumMs = SeekPreviewUtils.defaultQuantumMs;
  static const int _cacheLimit = 192;
  static const Duration _debounce = Duration(milliseconds: 25);
  static const Duration _frameSettleDelay = Duration(milliseconds: 25);
  static const int _prefetchRadius = 1;
  static const int _thumbWidth = 320;

  Player? _player;
  MediaReferenceGuard? _references;
  // ignore: unused_field
  VideoController? _controller; // Keep alive
  String? _loadedPath;
  bool _enabled = false;
  bool _disposed = false;
  bool _tuned = false;
  int _sourceGeneration = 0;

  final SeekPreviewLruCache<int, Uint8List> _cache = SeekPreviewLruCache(
    _cacheLimit,
  );

  Timer? _debounceTimer;
  Completer<Uint8List?>? _pendingCompleter;
  int? _pendingKey;
  int _pendingRequestId = 0;
  int _requestSequence = 0;
  bool _busy = false;

  final Queue<int> _prefetchQueue = Queue<int>();
  final Set<int> _prefetchScheduled = {};
  bool _prefetching = false;

  /// Serializes every seek/screenshot pair so foreground and prefetch work
  /// never drive the hidden player at the same time.
  Future<void> _workTail = Future<void>.value();

  @visibleForTesting
  Player? get playerForTesting => _player;

  bool get enabled => _enabled;
  bool get isReady => _player != null && _loadedPath != null;
  String? get loadedPath => _loadedPath;

  Future<void> setEnabled(bool value) async {
    if (_disposed || _enabled == value) return;
    _enabled = value;
    if (!value) {
      await _teardown();
    }
  }

  Future<void> setSource(String? path) async {
    if (_disposed) return;
    final normalized = path?.trim();
    if (normalized == null || normalized.isEmpty) {
      await _teardown();
      return;
    }
    if (!_enabled) {
      await _teardown();
      return;
    }
    if (_loadedPath == normalized && _player != null) return;
    _sourceGeneration++;
    _cancelPendingWork();
    _cache.clear();
    _prefetchQueue.clear();
    _prefetchScheduled.clear();
    _loadedPath = null;
    final generation = _sourceGeneration;
    final ensure = _ensureForTesting;
    await (ensure != null ? ensure() : _ensurePlayer());
    if (_disposed || generation != _sourceGeneration) return;
    final open = _openForTesting;
    if (open != null) {
      await open(normalized);
      if (_disposed || generation != _sourceGeneration) return;
      _loadedPath = normalized;
      return;
    }
    final p = _player;
    if (p == null) return;
    try {
      await _references?.prepare(normalized);
      if (_disposed || generation != _sourceGeneration || _player != p) return;
      await p.open(Media(normalized), play: false);
      if (_disposed || generation != _sourceGeneration) return;
      try {
        await p.setVolume(0);
      } catch (e) {
        if (kDebugMode) {
          debugPrint('Dacx: seek-preview setVolume failed: $e');
        }
      }
      // setVolume is another await; a newer source may have started.
      if (_disposed || generation != _sourceGeneration) return;
      _loadedPath = normalized;
    } catch (e) {
      if (_disposed || generation != _sourceGeneration) return;
      if (kDebugMode) {
        debugPrint('Dacx: seek-preview open failed: $e');
      }
      _loadedPath = null;
    }
  }

  Future<void> _ensurePlayer() async {
    if (_player != null) return;
    final player = Player();
    final controller = VideoController(
      player,
      // A Mac without accelerated OpenGL stops the app if this is on.
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration:
            HardwareAccelerationService.shouldEnableHardwareAcceleration(
              hwDec(),
            ),
      ),
    );
    _player = player;
    _controller = controller;
    _references = MediaReferenceGuard(player);
    try {
      await player.setVolume(0);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: seek-preview ensurePlayer setVolume failed: $e');
      }
    }
    await _applyTuning(player);
  }

  Future<void> _applyTuning(Player player) async {
    if (_tuned || _disposed) return;
    final platform = player.platform;
    if (platform is! NativePlayer) return;
    Future<void> trySet(String name, String value) async {
      if (_disposed || _player != player) return;
      try {
        await platform.setProperty(name, value);
      } catch (e) {
        if (kDebugMode) {
          debugPrint('Dacx: seek-preview setProperty $name failed: $e');
        }
      }
    }

    await trySet('audio', 'no');
    await trySet('ao', 'null');
    await trySet('sid', 'no');
    await trySet('hr-seek', 'yes');
    await trySet('hr-seek-framedrop', 'yes');
    await trySet('vd-lavc-skiploopfilter', 'all');
    await trySet('vd-lavc-fast', 'yes');
    await trySet('vf', 'scale=$_thumbWidth:-2');
    await trySet('cache', 'no');
    await trySet('hwdec', hwDec() == 'no' ? 'no' : 'auto-safe');
    if (_disposed || _player != player) return;
    _tuned = true;
  }

  /// Schedules a screenshot request for [target]. Returns the JPEG bytes.
  Future<Uint8List?> requestPreview(Duration target) {
    final hasPlayer = _player != null || _captureForTesting != null;
    if (_disposed || !_enabled || !hasPlayer || _loadedPath == null) {
      return Future.value(null);
    }
    final key = _quantize(target.inMilliseconds);
    final cached = _cache.get(key);
    if (cached != null) {
      _scheduleNeighborPrefetch(key);
      return Future.value(cached);
    }

    final pending = _pendingCompleter;
    if (pending != null && !pending.isCompleted) {
      _pendingKey = key;
      _debounceTimer?.cancel();
      _debounceTimer = Timer(_debounce, _runPending);
      return pending.future;
    }

    final completer = Completer<Uint8List?>();
    _pendingCompleter = completer;
    _pendingKey = key;
    _pendingRequestId = ++_requestSequence;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(_debounce, _runPending);
    return completer.future;
  }

  int _quantize(int ms) =>
      SeekPreviewUtils.quantizeMs(ms, quantumMs: _quantumMs);

  Future<void> _runPending() async {
    if (_busy || _disposed) return;
    final key = _pendingKey;
    final completer = _pendingCompleter;
    final requestId = _pendingRequestId;
    if (key == null || completer == null || completer.isCompleted) return;
    _busy = true;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    try {
      await _serializeWork(
        () => _runPendingWork(
          key: key,
          completer: completer,
          requestId: requestId,
          generation: _sourceGeneration,
        ),
      );
    } finally {
      _busy = false;
      if (!_disposed) {
        if (_pendingCompleter != null && !(_debounceTimer?.isActive ?? false)) {
          unawaited(Future.microtask(_runPending));
        } else if (_pendingCompleter == null) {
          unawaited(_drainPrefetch());
        }
      }
    }
  }

  Future<void> _runPendingWork({
    required int key,
    required Completer<Uint8List?> completer,
    required int requestId,
    required int generation,
  }) async {
    if (_disposed) {
      if (!completer.isCompleted) completer.complete(null);
      return;
    }
    if (generation != _sourceGeneration || requestId != _pendingRequestId) {
      // A source change, teardown or newer request replaced this work while it
      // waited for the player. Never complete or clear the newer request.
      if (!completer.isCompleted) completer.complete(null);
      return;
    }

    final cached = _cache.get(key);
    if (cached != null) {
      // Another hover may have retargeted the shared pending request while
      // this one waited. Leave it for its own debounce in that case.
      if (_pendingKey != key) return;
      if (!completer.isCompleted) completer.complete(cached);
      _clearPending(completer, requestId);
      _scheduleNeighborPrefetch(key);
      return;
    }

    Uint8List? bytes;
    try {
      bytes = await _captureAt(key, generation);
    } catch (e, stackTrace) {
      if (!completer.isCompleted) completer.completeError(e, stackTrace);
      _clearPending(completer, requestId);
      return;
    }
    if (_disposed) {
      if (!completer.isCompleted) completer.complete(null);
      return;
    }
    if (generation != _sourceGeneration) {
      if (!completer.isCompleted) completer.complete(null);
      return;
    }
    if (requestId != _pendingRequestId) {
      if (!completer.isCompleted) completer.complete(null);
      return;
    }
    // A newer key superseded this request on the same source. Keep the shared
    // completer pending so the next debounce can resolve the latest key.
    if (_pendingKey != key) return;
    if (!completer.isCompleted) completer.complete(bytes);
    _clearPending(completer, requestId);
    if (bytes != null) _scheduleNeighborPrefetch(key);
  }

  void _clearPending(Completer<Uint8List?> completer, int requestId) {
    if (requestId != _pendingRequestId) return;
    if (!identical(_pendingCompleter, completer)) return;
    _pendingCompleter = null;
    _pendingKey = null;
    _pendingRequestId = 0;
  }

  Future<Uint8List?> _captureAt(int key, int generation) async {
    if (_disposed || !_enabled || generation != _sourceGeneration) return null;
    final override = _captureForTesting;
    if (override != null) {
      final bytes = await override(key);
      if (_disposed || generation != _sourceGeneration) return null;
      if (bytes != null) _cache.put(key, bytes);
      return bytes;
    }
    final p = _player;
    if (p == null || _loadedPath == null) return null;
    try {
      await p.seek(Duration(milliseconds: key));
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: seek-preview seek failed: $e');
      }
    }
    if (_disposed || generation != _sourceGeneration || _player != p) {
      return null;
    }
    await Future<void>.delayed(_frameSettleDelay);
    if (_disposed || generation != _sourceGeneration || _player != p) {
      return null;
    }
    Uint8List? bytes;
    try {
      bytes = await p.screenshot(format: 'image/jpeg');
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: seek-preview screenshot failed: $e');
      }
      bytes = null;
    }
    if (_disposed || generation != _sourceGeneration || _player != p) {
      return null;
    }
    if (bytes != null) _cache.put(key, bytes);
    return bytes;
  }

  void _scheduleNeighborPrefetch(int aroundKey) {
    if (_disposed || !_enabled) return;
    for (int i = 1; i <= _prefetchRadius; i++) {
      final ahead = aroundKey + i * _quantumMs;
      final behind = aroundKey - i * _quantumMs;
      if (ahead >= 0 &&
          _cache.get(ahead) == null &&
          _prefetchScheduled.add(ahead)) {
        _prefetchQueue.add(ahead);
      }
      if (behind >= 0 &&
          _cache.get(behind) == null &&
          _prefetchScheduled.add(behind)) {
        _prefetchQueue.add(behind);
      }
    }
    unawaited(_drainPrefetch());
  }

  Future<void> _drainPrefetch() async {
    if (_prefetching || _busy || _disposed || !_enabled) return;
    if (_prefetchQueue.isEmpty) return;
    _prefetching = true;
    try {
      while (!_disposed &&
          _enabled &&
          !_busy &&
          _pendingCompleter == null &&
          _prefetchQueue.isNotEmpty) {
        final key = _prefetchQueue.removeFirst();
        _prefetchScheduled.remove(key);
        if (_cache.get(key) != null) continue;
        final generation = _sourceGeneration;
        await _serializeWork(() async {
          if (_disposed || !_enabled || generation != _sourceGeneration) {
            return;
          }
          if (_cache.get(key) != null) return;
          await _captureAt(key, generation);
        });
        await Future<void>.delayed(Duration.zero);
      }
    } finally {
      _prefetching = false;
    }
  }

  /// Runs [work] after all previously queued seek/screenshot work. The tail
  /// always advances so one failed capture cannot deadlock later requests.
  Future<void> _serializeWork(Future<void> Function() work) {
    final previous = _workTail;
    final completer = Completer<void>();
    _workTail = completer.future;
    return () async {
      try {
        await previous;
        await work();
      } finally {
        if (!completer.isCompleted) completer.complete();
      }
    }();
  }

  void _cancelPendingWork() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    final completer = _pendingCompleter;
    _pendingCompleter = null;
    _pendingKey = null;
    _pendingRequestId = 0;
    if (completer != null && !completer.isCompleted) {
      completer.complete(null);
    }
  }

  Future<void> _teardown() async {
    // Advance before cancelling so any in-flight capture fails its generation
    // check even if it resumes while this teardown awaits the player disposal.
    _sourceGeneration++;
    _cancelPendingWork();
    _prefetchQueue.clear();
    _prefetchScheduled.clear();
    _cache.clear();
    final p = _player;
    _controller = null;
    _player = null;
    _references = null;
    _loadedPath = null;
    _tuned = false;
    if (p != null) {
      try {
        await p.dispose();
      } catch (e) {
        if (kDebugMode) {
          debugPrint('Dacx: seek-preview teardown dispose failed: $e');
        }
      }
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    await _teardown();
  }
}
