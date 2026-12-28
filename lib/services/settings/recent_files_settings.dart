part of '../settings_service.dart';

mixin _RecentFilesSettings on _SettingsHost {
  List<String>? _recentFilesCache;
  Future<void> _recentFilesWrites = Future<void>.value();
  int _recentFilesWritesQueued = 0;
  int _bookmarkRetentionSeq = 0;
  final Map<int, Set<String>> _retainedBookmarks = <int, Set<String>>{};
  bool _bookmarkRetentionDisposed = false;

  /// One set per running existence check: the paths added since it started.
  final List<Set<String>> _addedDuringChecks = [];

  bool get _recentFilesWritesPending => _recentFilesWritesQueued > 0;

  // Cached and read only. Every writer of the recents key clears it.
  List<String> get recentFiles {
    return _recentFilesCache ??= List<String>.unmodifiable(
      _readStoredRecentFiles(),
    );
  }

  String? get lastOpenDirectory {
    final stored = _prefs.stringOrNull(_kLastOpenDirectory)?.trim();
    return (stored == null || stored.isEmpty) ? null : stored;
  }

  set lastOpenDirectory(String? value) {
    final normalized = value?.trim() ?? '';
    if (normalized.isEmpty || !_isSafeDirectoryPath(normalized)) {
      if (_prefs.containsKey(_kLastOpenDirectory)) {
        _prefs.remove(_kLastOpenDirectory);
      }
      return;
    }
    if (_prefs.stringOrNull(_kLastOpenDirectory) == normalized) return;
    _prefs.setString(_kLastOpenDirectory, normalized);
  }

  void addRecentFile(String path) {
    final normalizedPath = path.trim();
    if (!_isSafeFilePath(normalizedPath)) return;
    for (final added in _addedDuringChecks) {
      added.add(normalizedPath);
    }
    final mergingStore = MergingPreferencesStore.active;
    if (mergingStore != null) {
      _addRecentFileToMergingStore(mergingStore, normalizedPath);
      return;
    }
    if (_useMacRecentFilesLock) {
      _addRecentFileWithMacLock(normalizedPath);
      return;
    }
    final current = recentFiles;
    final files = _recentFilesWith(current, normalizedPath);
    if (listEquals(files, current)) return;
    _recentFilesCache = null;
    _prefs.setString(_kRecentFiles, jsonEncode(files));
    _pruneBookmarksToList(files);
    notifyListeners();
  }

  List<String> _recentFilesWith(List<String> current, String path) {
    final files = List<String>.from(current)..remove(path);
    files.insert(0, path);
    if (files.length > SettingsService.maxRecentFiles) {
      files.removeRange(SettingsService.maxRecentFiles, files.length);
    }
    return files;
  }

  String get _prefixedRecentFilesKey =>
      '${MergingPreferencesStore.keyPrefix}$_kRecentFiles';

  bool get _useMacRecentFilesLock {
    if (MergingPreferencesStore.active != null) return false;
    if (SettingsService.macRecentFilesLockForTesting) return true;
    return Platform.isMacOS &&
        SharedPreferencesStorePlatform.instance
            is! InMemorySharedPreferencesStore;
  }

  String get _macRecentFilesLockTarget =>
      p.join(p.dirname(InstanceModeService.flagFilePath()), 'recent_files');

  void _addRecentFileWithMacLock(String path) {
    final optimistic = _recentFilesWith(recentFiles, path);
    final changed = !listEquals(optimistic, recentFiles);
    if (changed) {
      _recentFilesCache = List<String>.unmodifiable(optimistic);
      notifyListeners();
    }
    _enqueueRecentFilesWrite(() async {
      late List<String> latest;
      await StorageFileLock.withLock(_macRecentFilesLockTarget, () async {
        await _prefs.reload();
        latest = _recentFilesWith(_readStoredRecentFiles(), path);
        final written = await _prefs.setString(
          _kRecentFiles,
          jsonEncode(latest),
        );
        if (!written) {
          throw StateError('Recent files could not be saved.');
        }
        _recentFilesCache = List<String>.unmodifiable(latest);
        _pruneBookmarksToList(latest);
      });
      if (!_bookmarkRetentionDisposed && !listEquals(latest, optimistic)) {
        notifyListeners();
      }
    });
  }

  void _clearRecentFilesWithMacLock() {
    final hadRecents = _prefs.containsKey(_kRecentFiles);
    _recentFilesCache = const <String>[];
    if (hadRecents) notifyListeners();
    _enqueueRecentFilesWrite(() async {
      var hadLatest = false;
      var prunedLate = false;
      await StorageFileLock.withLock(_macRecentFilesLockTarget, () async {
        await _prefs.reload();
        hadLatest = _prefs.containsKey(_kRecentFiles);
        final removed = await _prefs.remove(_kRecentFiles);
        if (!removed) {
          throw StateError('Recent files could not be cleared.');
        }
        _recentFilesCache = const <String>[];
        prunedLate = _pruneBookmarksToList(const <String>[]);
      });
      if (!_bookmarkRetentionDisposed && (hadLatest || prunedLate)) {
        notifyListeners();
      }
    });
  }

  void _addRecentFileToMergingStore(
    MergingPreferencesStore store,
    String path,
  ) {
    final optimistic = _recentFilesWith(recentFiles, path);
    final changed = !listEquals(optimistic, recentFiles);
    if (changed) {
      _recentFilesCache = List<String>.unmodifiable(optimistic);
      notifyListeners();
    }
    _enqueueRecentFilesWrite(() async {
      final result = await store.updateValue(_prefixedRecentFilesKey, (raw) {
        final latest = _decodeStoredRecentFiles(raw is String ? raw : '');
        return jsonEncode(_recentFilesWith(latest, path));
      });
      if (!result.ok) {
        _recordRecentFilesPersistenceError(
          StateError('Recent files could not be saved.'),
        );
        return;
      }
      final saved = _decodeStoredRecentFiles(
        result.value is String ? result.value as String : '',
      );
      final reloaded = await _reloadPreferencesFromStore();
      final latest = reloaded ? _readStoredRecentFiles() : saved;
      _recentFilesCache = reloaded ? null : List<String>.unmodifiable(saved);
      if (_pruneBookmarksToList(latest)) {
        // The bookmark rewrite is another platform write. Joining the store's
        // queue keeps a caller's next read from racing that prune.
        await _reloadPreferencesFromStore();
      }
      if (!_bookmarkRetentionDisposed && !listEquals(latest, optimistic)) {
        notifyListeners();
      }
    });
  }

  void _clearRecentFilesInMergingStore(MergingPreferencesStore store) {
    final hadRecents = _prefs.containsKey(_kRecentFiles);
    _recentFilesCache = const <String>[];
    if (hadRecents) notifyListeners();
    _enqueueRecentFilesWrite(() async {
      final result = await store.updateValue(
        _prefixedRecentFilesKey,
        (_) => null,
      );
      if (!result.ok) {
        _recordRecentFilesPersistenceError(
          StateError('Recent files could not be cleared.'),
        );
        return;
      }
      final reloaded = await _reloadPreferencesFromStore();
      final latest = reloaded ? _readStoredRecentFiles() : const <String>[];
      _recentFilesCache = reloaded ? null : const <String>[];
      final prunedLate = _pruneBookmarksToList(latest);
      if (prunedLate) await _reloadPreferencesFromStore();
      if (!_bookmarkRetentionDisposed &&
          (result.previous != null || prunedLate)) {
        notifyListeners();
      }
    });
  }

  Future<bool> _reloadPreferencesFromStore() async {
    try {
      await _prefs.reload();
      return true;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: recent files reload failed: $e');
      }
      return false;
    }
  }

  void _enqueueRecentFilesWrite(Future<void> Function() body) {
    unawaited(
      _enqueueRecentFilesOperation<void>(() async {
        await body();
      }, null),
    );
  }

  Future<T> _enqueueRecentFilesOperation<T>(
    Future<T> Function() body,
    T fallback,
  ) {
    _recentFilesWritesQueued++;
    final previous = _recentFilesWrites;
    final result = previous.then<T>((_) async {
      try {
        return await body();
      } catch (error) {
        _recordRecentFilesPersistenceError(error);
        return fallback;
      } finally {
        _recentFilesWritesQueued--;
      }
    });
    _recentFilesWrites = result.then<void>((_) {});
    return result;
  }

  Future<void> _flushRecentFilesWrites() async {
    // An idle lane must not await the completed future from construction.
    // Its callbacks belong to the constructor's zone, so awaiting it after a
    // fake-async or runAsync transition would never complete.
    if (_recentFilesWritesQueued == 0) return;
    while (true) {
      final tail = _recentFilesWrites;
      await tail;
      if (identical(tail, _recentFilesWrites)) return;
    }
  }

  void _recordRecentFilesPersistenceError(Object error) {
    if (kDebugMode) {
      debugPrint('Dacx: recent files persistence failed: $error');
    }
  }

  String? _bookmarkMapRaw;
  Map<String, String> _bookmarkMapCache = const <String, String>{};

  /// A fresh, mutable copy. The decoded map is reused while the stored string
  /// is unchanged; this runs on every queue change.
  Map<String, String> _readBookmarkMap() {
    final raw = _prefs.stringOrNull(_kFileBookmarks);
    if (raw == null || raw.isEmpty) return <String, String>{};
    if (!identical(raw, _bookmarkMapRaw)) {
      _bookmarkMapCache = _decodeBookmarkMap(raw);
      _bookmarkMapRaw = raw;
    }
    return Map<String, String>.of(_bookmarkMapCache);
  }

  Map<String, String> _decodeBookmarkMap(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final result = <String, String>{};
        decoded.forEach((k, v) {
          if (k is String && v is String && k.isNotEmpty && v.isNotEmpty) {
            result[k] = v;
          }
        });
        return result;
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: file bookmarks decode failed: $e');
      }
    }
    return <String, String>{};
  }

  void _writeBookmarkMap(Map<String, String> map) {
    if (map.isEmpty) {
      _prefs.remove(_kFileBookmarks);
    } else {
      _prefs.setString(_kFileBookmarks, jsonEncode(map));
    }
  }

  String? fileBookmark(String path) {
    final normalized = path.trim();
    if (normalized.isEmpty) return null;
    return _readBookmarkMap()[normalized];
  }

  void setFileBookmark(String path, String bookmark) {
    final normalized = path.trim();
    if (!_isSafeFilePath(normalized) || bookmark.isEmpty) return;
    final map = _readBookmarkMap();
    if (map[normalized] == bookmark) return;
    map[normalized] = bookmark;
    _writeBookmarkMap(map);
  }

  /// Stores several bookmarks with one write.
  void setFileBookmarks(Map<String, String> bookmarks) {
    final map = _readBookmarkMap();
    var changed = false;
    bookmarks.forEach((path, bookmark) {
      final normalized = path.trim();
      if (!_isSafeFilePath(normalized) || bookmark.isEmpty) return;
      if (map[normalized] == bookmark) return;
      map[normalized] = bookmark;
      changed = true;
    });
    if (changed) _writeBookmarkMap(map);
  }

  void removeFileBookmark(String path) {
    final normalized = path.trim();
    if (normalized.isEmpty) return;
    final map = _readBookmarkMap();
    if (map.remove(normalized) != null) {
      _writeBookmarkMap(map);
    }
  }

  /// Keeps bookmarks covering any of [paths] until the returned token is
  /// released. The live queue and pending loads use this so a Recents prune
  /// cannot drop a bookmark that the next queue item still needs.
  int retainBookmarksFor(Iterable<String> paths) {
    final token = ++_bookmarkRetentionSeq;
    if (_bookmarkRetentionDisposed) return token;
    _retainedBookmarks[token] = _normalizeRetainedPaths(paths);
    _pruneBookmarksToList(recentFiles);
    return token;
  }

  /// Replaces the paths covered by [token]. Unknown tokens are ignored so a
  /// late callback cannot resurrect retention after release.
  void updateRetainedBookmarks(int token, Iterable<String> paths) {
    if (_bookmarkRetentionDisposed) return;
    if (!_retainedBookmarks.containsKey(token)) return;
    _retainedBookmarks[token] = _normalizeRetainedPaths(paths);
    _pruneBookmarksToList(recentFiles);
  }

  void releaseRetainedBookmarks(int token) {
    if (_bookmarkRetentionDisposed) return;
    if (_retainedBookmarks.remove(token) == null) return;
    _pruneBookmarksToList(recentFiles);
  }

  Set<String> _normalizeRetainedPaths(Iterable<String> paths) {
    final normalized = <String>{};
    for (final raw in paths) {
      final path = BookmarkRetentionPolicy.normalize(raw);
      if (path.isNotEmpty) normalized.add(path);
    }
    return normalized;
  }

  @override
  void dispose() {
    _bookmarkRetentionDisposed = true;
    _retainedBookmarks.clear();
    super.dispose();
  }

  String? coveringBookmarkKey(String path) {
    final map = _readBookmarkMap();
    return BookmarkRetentionPolicy.coveringKey(path, map.keys);
  }

  bool _pruneBookmarksToList(List<String> keep) {
    final map = _readBookmarkMap();
    if (map.isEmpty) return false;
    final pinned = screenshotDir;
    final retained = _normalizeRetainedPaths([...keep, ?pinned]);
    for (final paths in _retainedBookmarks.values) {
      retained.addAll(paths);
    }
    final before = map.length;
    map.removeWhere(
      (k, _) => !BookmarkRetentionPolicy.coversAnyNormalized(k, retained),
    );
    if (map.length == before) return false;
    _writeBookmarkMap(map);
    return true;
  }

  /// Drops Recents entries whose target is gone. Existence checks run off the
  /// UI isolate so a slow or stale mount never freezes the app.
  ///
  /// The checks run before the tracked recents lane: a dead share can take many
  /// seconds to answer, and exit, reset and other windows wait for the lane.
  /// Only the write runs in it, so reset cannot clear prefs in the middle.
  Future<bool> pruneRecentFiles({bool notifyListeners = true}) async {
    final added = <String>{};
    _addedDuringChecks.add(added);
    final Set<String> missing;
    try {
      missing = await _missingRecentFiles(recentFiles);
    } catch (error) {
      _recordRecentFilesPersistenceError(error);
      return false;
    } finally {
      _addedDuringChecks.remove(added);
    }
    missing.removeAll(added);
    if (missing.isEmpty || _bookmarkRetentionDisposed) return false;
    return _enqueueRecentFilesOperation(
      () => _removeRecentFiles(missing, notifyListeners: notifyListeners),
      false,
    );
  }

  /// Applies to the latest on-disk list, which may have changed meanwhile.
  Future<bool> _removeRecentFiles(
    Set<String> missing, {
    required bool notifyListeners,
  }) async {
    if (_useMacRecentFilesLock) {
      return _removeRecentFilesWithMacLock(
        missing,
        notifyListeners: notifyListeners,
      );
    }
    final mergingStore = MergingPreferencesStore.active;
    if (mergingStore != null) {
      final result = await mergingStore.updateValue(_prefixedRecentFilesKey, (
        raw,
      ) {
        final current = _decodeStoredRecentFiles(raw is String ? raw : '');
        final pruned = current
            .where((path) => !missing.contains(path))
            .toList(growable: false);
        return pruned.isEmpty ? null : jsonEncode(pruned);
      });
      if (!result.ok) {
        _recordRecentFilesPersistenceError(
          StateError('Recent files could not be pruned.'),
        );
        return false;
      }
      final saved = _decodeStoredRecentFiles(
        result.value is String ? result.value as String : '',
      );
      final reloaded = await _reloadPreferencesFromStore();
      final latest = reloaded ? _readStoredRecentFiles() : saved;
      _recentFilesCache = reloaded ? null : List<String>.unmodifiable(saved);
      if (_pruneBookmarksToList(latest)) await _reloadPreferencesFromStore();
      final changed = result.previous != result.value;
      if (changed && notifyListeners && !_bookmarkRetentionDisposed) {
        this.notifyListeners();
      }
      return changed;
    }
    final currentRaw = _prefs.stringOrNull(_kRecentFiles);
    if (currentRaw == null) return false;
    final pruned = _decodeStoredRecentFiles(currentRaw)
        .where((path) => !missing.contains(path))
        .toList(growable: false);
    final nextRaw = pruned.isEmpty ? null : jsonEncode(pruned);
    if (nextRaw == currentRaw) return false;

    // The platform write is awaited inside the tracked recents lane so reset
    // cannot clear prefs before this prune has committed.
    _recentFilesCache = null;
    final bool written;
    if (nextRaw == null) {
      written = await _prefs.remove(_kRecentFiles);
    } else {
      written = await _prefs.setString(_kRecentFiles, nextRaw);
    }
    if (!written) {
      _recordRecentFilesPersistenceError(
        StateError('Recent files could not be pruned.'),
      );
      return false;
    }
    _pruneBookmarksToList(pruned);
    if (notifyListeners) {
      this.notifyListeners();
    }
    return true;
  }

  Future<Set<String>> _missingRecentFiles(List<String> entries) async {
    final existingFiles = await PathProbe.existingFiles(
      entries
          .where((path) => !PlayableSource.isSupportedUrl(path))
          .toList(growable: false),
    );
    final missing = <String>{};
    for (final path in entries) {
      if (PlayableSource.isSupportedUrl(path)) {
        if (!PlayableSource.isDisplaySafeUrl(path)) missing.add(path);
        continue;
      }
      if (existingFiles.contains(path)) continue;
      if (Platform.isMacOS && await _bookmarkedPathExists(path)) continue;
      missing.add(path);
    }
    return missing;
  }

  Future<bool> _removeRecentFilesWithMacLock(
    Set<String> missing, {
    required bool notifyListeners,
  }) async {
    var changed = false;
    try {
      await StorageFileLock.withLock(_macRecentFilesLockTarget, () async {
        await _prefs.reload();
        final currentRaw = _prefs.stringOrNull(_kRecentFiles);
        final pruned = _readStoredRecentFiles()
            .where((path) => !missing.contains(path))
            .toList(growable: false);
        final nextRaw = pruned.isEmpty ? null : jsonEncode(pruned);
        _recentFilesCache = null;
        if (nextRaw == currentRaw) return;
        final bool written;
        if (nextRaw == null) {
          written = await _prefs.remove(_kRecentFiles);
        } else {
          written = await _prefs.setString(_kRecentFiles, nextRaw);
        }
        if (!written) {
          throw StateError('Recent files could not be pruned.');
        }
        _recentFilesCache = List<String>.unmodifiable(pruned);
        _pruneBookmarksToList(pruned);
        changed = true;
      });
    } catch (error) {
      _recordRecentFilesPersistenceError(error);
      return false;
    }
    if (changed && notifyListeners && !_bookmarkRetentionDisposed) {
      this.notifyListeners();
    }
    return changed;
  }

  void clearRecentFiles() {
    final mergingStore = MergingPreferencesStore.active;
    if (mergingStore != null) {
      _clearRecentFilesInMergingStore(mergingStore);
      return;
    }
    if (_useMacRecentFilesLock) {
      _clearRecentFilesWithMacLock();
      return;
    }
    _recentFilesCache = null;
    final hadRecents = _prefs.containsKey(_kRecentFiles);
    if (hadRecents) _prefs.remove(_kRecentFiles);
    final prunedBookmarks = _pruneBookmarksToList(const <String>[]);
    if (!hadRecents && !prunedBookmarks) return;
    notifyListeners();
  }

  List<String> _decodeStoredRecentFiles(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<String>()
          .map((entry) => entry.trim())
          .where((entry) => entry.isNotEmpty)
          .toList(growable: false);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: recent files decode failed: $e');
      }
      return [];
    }
  }

  List<String> _readStoredRecentFiles() {
    final raw = _prefs.stringOrNull(_kRecentFiles);
    if (raw == null) return const [];
    return _decodeStoredRecentFiles(raw);
  }

  /// The macOS sandbox can deny a plain stat outside an active security
  /// scope. Resolve the saved bookmark and check inside its scope; a bookmark
  /// that no longer resolves means the target is gone.
  Future<bool> _bookmarkedPathExists(String path) async {
    final key = coveringBookmarkKey(path);
    if (key == null) return false;
    final bookmark = fileBookmark(key);
    if (bookmark == null) return false;
    final ResolvedBookmark? resolved;
    try {
      resolved = await BookmarkService.resolveAndStart(bookmark);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: recent file bookmark resolve failed: $e');
      }
      return false;
    }
    if (resolved == null) return false;
    try {
      final refreshed = resolved.refreshed;
      if (resolved.stale &&
          refreshed != null &&
          refreshed.isNotEmpty &&
          fileBookmark(key) == bookmark) {
        // Still stored: a reset during the check must stay a reset.
        setFileBookmark(key, refreshed);
      }
      final relative = BookmarkRetentionPolicy.normalize(path)
          .substring(BookmarkRetentionPolicy.normalize(key).length);
      final target = '${resolved.path}$relative';
      return await PathProbe.fileOrDirectoryExists(target);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Dacx: bookmarked recent file check failed: $e');
      }
      return false;
    } finally {
      await BookmarkService.stop(resolved.token);
    }
  }
}
