import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../playback/seek_preview_utils.dart';

/// Generates thumbnail previews for the seek bar by running a hidden,
/// muted secondary [Player] that we seek to the requested timestamp and
/// screenshot on demand.
class SeekPreviewService {
  SeekPreviewService({
    @visibleForTesting this._captureForTesting,
    @visibleForTesting this._ensureForTesting,
    @visibleForTesting this._openForTesting,
  });

  final Future<Uint8List?> Function(int key)? _captureForTesting;
  final Future<void> Function()? _ensureForTesting;
  final Future<void> Function(String path)? _openForTesting;

  @visibleForTesting
  void markReadyForTesting(String path) => _loadedPath = path;

  static const int _quantumMs = SeekPreviewUtils.defaultQuantumMs;
  static const int _cacheLimit = 192;
  static const Duration _debounce = Duration(milliseconds: 25);
  static const Duration _frameSettleDelay = Duration(milliseconds: 25);
  static const int _prefetchRadius = 1;
  static const int _thumbWidth = 320;

  Player? _player;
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
  bool _busy = false;

  final Queue<int> _prefetchQueue = Queue<int>();
  final Set<int> _prefetchScheduled = {};
  bool _prefetching = false;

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
      _loadedPath = null;
      return;
    }
    if (_loadedPath == normalized && _player != null) return;
    _sourceGeneration++;
    final generation = _sourceGeneration;
    final pendingCompleter = _pendingCompleter;
    if (pendingCompleter != null && !pendingCompleter.isCompleted) {
      pendingCompleter.complete(null);
    }
    _pendingCompleter = null;
    _pendingKey = null;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _cache.clear();
    _prefetchQueue.clear();
    _prefetchScheduled.clear();
    _loadedPath = null;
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
    final controller = VideoController(player);
    _player = player;
    _controller = controller;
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
    await trySet('hwdec', 'auto-safe');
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

    if (_pendingCompleter != null && !_pendingCompleter!.isCompleted) {
      _pendingKey = key;
      _debounceTimer?.cancel();
      _debounceTimer = Timer(_debounce, _runPending);
      return _pendingCompleter!.future;
    }

    final completer = Completer<Uint8List?>();
    _pendingCompleter = completer;
    _pendingKey = key;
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
    if (key == null || completer == null) return;
    _busy = true;
    try {
      final cached = _cache.get(key);
      if (cached != null) {
        if (!completer.isCompleted) completer.complete(cached);
        _pendingCompleter = null;
        _pendingKey = null;
        if (!_disposed) _scheduleNeighborPrefetch(key);
        return;
      }
      final bytes = await _captureAt(key);
      if (_disposed) {
        if (!completer.isCompleted) completer.complete(null);
        return;
      }
      if (_pendingKey != key) return;
      if (!completer.isCompleted) completer.complete(bytes);
      _pendingCompleter = null;
      _pendingKey = null;
      if (bytes != null) _scheduleNeighborPrefetch(key);
    } finally {
      _busy = false;
      if (!_disposed) {
        if (_pendingCompleter != null && !(_debounceTimer?.isActive ?? false)) {
          unawaited(Future.microtask(_runPending));
        } else {
          unawaited(_drainPrefetch());
        }
      }
    }
  }

  Future<Uint8List?> _captureAt(int key) async {
    if (_disposed) return null;
    final override = _captureForTesting;
    if (override != null) {
      final bytes = await override(key);
      if (!_disposed && bytes != null) _cache.put(key, bytes);
      return bytes;
    }
    final p = _player;
    if (p == null || _loadedPath == null) return null;
    final generation = _sourceGeneration;
    try {
      await p.seek(Duration(milliseconds: key));
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: seek-preview seek failed: $e');
      }
    }
    if (_disposed) return null;
    await Future<void>.delayed(_frameSettleDelay);
    if (_disposed) return null;
    Uint8List? bytes;
    try {
      bytes = await p.screenshot(format: 'image/jpeg');
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: seek-preview screenshot failed: $e');
      }
      bytes = null;
    }
    if (_disposed) return null;
    if (generation != _sourceGeneration) return null;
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
    if (_prefetching || _busy) return;
    if (_prefetchQueue.isEmpty) return;
    _prefetching = true;
    try {
      while (!_disposed &&
          _enabled &&
          !_busy &&
          _prefetchQueue.isNotEmpty &&
          _pendingCompleter == null) {
        final key = _prefetchQueue.removeFirst();
        _prefetchScheduled.remove(key);
        if (_cache.get(key) != null) continue;
        await _captureAt(key);
        await Future<void>.delayed(Duration.zero);
      }
    } finally {
      _prefetching = false;
    }
  }

  Future<void> _teardown() async {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    if (_pendingCompleter != null && !_pendingCompleter!.isCompleted) {
      _pendingCompleter!.complete(null);
    }
    _pendingCompleter = null;
    _pendingKey = null;
    _prefetchQueue.clear();
    _prefetchScheduled.clear();
    _cache.clear();
    final p = _player;
    _controller = null;
    _player = null;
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
