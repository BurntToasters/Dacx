part of '../settings_service.dart';

mixin _ResumeSettings on _SettingsHost {
  final Set<String> _removedResumeKeys = {};

  Map<String, ResumeEntry>? _resumePositionsCache;
  Timer? _resumePersistTimer;
  Future<void>? _resumePersistInFlight;
  bool _resumePersistRequested = false;
  int _resumeAccessCounter = 0;
  int _lastResumeTouchWallMs = 0;

  void _migrateResumePositionsToStore() {
    if (_resumeStore is PrefsResumePositionStore) return;
    if (!_prefs.containsKey(_kResumePositions)) return;
    final legacy = ResumePositionStore.decode(
      _prefs.stringOrNull(_kResumePositions),
    );
    Map<String, ResumeEntry> disk;
    try {
      disk = _resumeStore.load();
    } catch (_) {
      disk = <String, ResumeEntry>{};
    }
    final merged = Map<String, ResumeEntry>.of(disk);
    legacy.forEach((key, entry) {
      final existing = merged[key];
      if (existing == null || entry.lastAccessMs >= existing.lastAccessMs) {
        merged[key] = entry;
      }
    });
    _raiseResumeCounter(merged);
    _resumePositionsCache = Map<String, ResumeEntry>.of(merged);
    if (legacy.isNotEmpty) {
      unawaited(_resumeStore.save(merged));
    }
    unawaited(_prefs.remove(_kResumePositions));
  }

  /// Writes any pending resume-position cache to disk now. Completes when
  /// the platform write finishes, so exit paths can await it.
  Future<void> flushResumePositions() {
    _resumePersistTimer?.cancel();
    _resumePersistTimer = null;
    return _persistResumePositions();
  }

  Map<String, ResumeEntry> _readResumePositions() {
    final cached = _resumePositionsCache;
    if (cached != null) {
      return Map<String, ResumeEntry>.of(cached);
    }
    final result = _resumeStore.load();
    _raiseResumeCounter(result);
    _resumePositionsCache = Map<String, ResumeEntry>.of(result);
    return result;
  }

  void _raiseResumeCounter(Map<String, ResumeEntry> entries) {
    for (final entry in entries.values) {
      if (entry.lastAccessMs > _resumeAccessCounter) {
        _resumeAccessCounter = entry.lastAccessMs;
      }
    }
  }

  /// Returns saved resume position in milliseconds, or null if none.
  int? resumePositionFor(String path) {
    if (!resumePlaybackEnabled) return null;
    final normalized = path.trim();
    if (normalized.isEmpty) return null;
    final positions = _readResumePositions();
    final entry = positions[normalized];
    if (entry == null) return null;
    // Touch the access timestamp so frequently-replayed files survive LRU
    // eviction even when many other files are saved between visits.
    final now = DateTime.now().millisecondsSinceEpoch;
    final alreadyNewest =
        entry.lastAccessMs > 0 && entry.lastAccessMs == _resumeAccessCounter;
    if (alreadyNewest && now - _lastResumeTouchWallMs <= 1000) {
      return entry.positionMs;
    }
    _lastResumeTouchWallMs = now;
    final nextAccess = entry.lastAccessMs >= _resumeAccessCounter
        ? entry.lastAccessMs + 1
        : ++_resumeAccessCounter;
    _resumeAccessCounter = nextAccess;
    positions[normalized] = ResumeEntry(
      positionMs: entry.positionMs,
      lastAccessMs: nextAccess,
    );
    _resumePositionsCache = Map<String, ResumeEntry>.of(positions);
    _scheduleResumePersist();
    return entry.positionMs;
  }

  void _scheduleResumePersist() {
    _resumePersistRequested = true;
    _resumePersistTimer?.cancel();
    _resumePersistTimer = Timer(_resumePersistDebounce, () {
      _resumePersistTimer = null;
      unawaited(_persistResumePositions());
    });
  }

  Future<void> _persistResumePositions() {
    final inFlight = _resumePersistInFlight;
    if (inFlight != null) return inFlight;
    final tracked = _drainResumePositions().whenComplete(() {
      _resumePersistInFlight = null;
    });
    _resumePersistInFlight = tracked;
    return tracked;
  }

  Future<void> _drainResumePositions() async {
    do {
      _resumePersistRequested = false;
      _resumePersistTimer?.cancel();
      _resumePersistTimer = null;
      final positions = _resumePositionsCache ?? _readResumePositions();
      final removed = Set<String>.of(_removedResumeKeys);
      _removedResumeKeys.clear();
      try {
        final merged = await _resumeStore.save(positions, removed: removed);
        if (_resumePersistTimer == null &&
            identical(_resumePositionsCache, positions)) {
          _raiseResumeCounter(merged);
          _resumePositionsCache = Map<String, ResumeEntry>.of(merged);
        }
      } catch (e) {
        _removedResumeKeys.addAll(removed);
        if (kDebugMode) {
          debugPrint('Dacx: resume positions save failed: $e');
        }
      }
      // A newer timer may already have fired and joined this save, so the
      // request must outlive the timer itself.
    } while (_resumePersistRequested);
  }

  /// Stores [positionMs] for [path]. Pass null/0 to clear.
  void saveResumePosition(String path, int? positionMs) {
    final normalized = path.trim();
    if (!_isSafeFilePath(normalized)) return;
    final positions = _readResumePositions();
    if (positionMs == null || positionMs <= 0) {
      if (positions.remove(normalized) == null) return;
      _removedResumeKeys.add(normalized);
    } else {
      _removedResumeKeys.remove(normalized);
      final nextAccess = ++_resumeAccessCounter;
      positions[normalized] = ResumeEntry(
        positionMs: positionMs,
        lastAccessMs: nextAccess,
      );
    }
    if (positions.length > SettingsService.maxResumeEntries) {
      // True LRU eviction: drop the entries whose lastAccessMs is oldest.
      final entries = positions.entries.toList()
        ..sort((a, b) => a.value.lastAccessMs.compareTo(b.value.lastAccessMs));
      final overflow = positions.length - SettingsService.maxResumeEntries;
      for (var i = 0; i < overflow; i++) {
        positions.remove(entries[i].key);
        _removedResumeKeys.add(entries[i].key);
      }
    }
    _resumePositionsCache = Map<String, ResumeEntry>.of(positions);
    _scheduleResumePersist();
  }

  void clearAllResumePositions() {
    _resumePersistTimer?.cancel();
    _resumePersistTimer = null;
    _resumePersistRequested = false;
    _resumePositionsCache = <String, ResumeEntry>{};
    _removedResumeKeys.clear();
    _prefs.remove(_kResumePositions);
    unawaited(_resumeStore.clear());
    notifyListeners();
  }
}
