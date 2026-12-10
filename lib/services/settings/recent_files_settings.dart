part of '../settings_service.dart';

mixin _RecentFilesSettings on _SettingsHost {
  List<String>? _recentFilesCache;
  int _bookmarkRetentionSeq = 0;
  final Map<int, Set<String>> _retainedBookmarks = <int, Set<String>>{};
  bool _bookmarkRetentionDisposed = false;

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
    final current = recentFiles;
    final files = List<String>.from(current)..remove(normalizedPath);
    files.insert(0, normalizedPath);
    if (files.length > SettingsService.maxRecentFiles) {
      files.removeRange(SettingsService.maxRecentFiles, files.length);
    }
    if (listEquals(files, current)) return;
    _recentFilesCache = null;
    _prefs.setString(_kRecentFiles, jsonEncode(files));
    _pruneBookmarksToList(files);
    notifyListeners();
  }

  Map<String, String> _readBookmarkMap() {
    final raw = _prefs.stringOrNull(_kFileBookmarks);
    if (raw == null || raw.isEmpty) return <String, String>{};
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
    final retained = <String>{
      ...keep,
      ?pinned,
      for (final paths in _retainedBookmarks.values) ...paths,
    };
    final before = map.length;
    map.removeWhere(
      (k, _) => !BookmarkRetentionPolicy.shouldKeepKey(k, retained),
    );
    if (map.length == before) return false;
    _writeBookmarkMap(map);
    return true;
  }

  /// Drops Recents entries whose target is gone. Existence checks run off the
  /// UI isolate so a slow or stale mount never freezes the app.
  Future<bool> pruneRecentFiles({bool notifyListeners = true}) async {
    final raw = _prefs.stringOrNull(_kRecentFiles);
    if (raw == null) return false;
    final entries = _decodeStoredRecentFiles(raw);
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

    // Recents may have changed while the checks ran; apply the result to the
    // current list so concurrent adds and removes are not lost.
    final currentRaw = _prefs.stringOrNull(_kRecentFiles);
    if (currentRaw == null) return false;
    final pruned = _decodeStoredRecentFiles(currentRaw)
        .where((path) => !missing.contains(path))
        .toList(growable: false);
    final nextRaw = pruned.isEmpty ? null : jsonEncode(pruned);
    if (nextRaw == currentRaw) return false;

    // No await between the re-read and these writes: the in-memory prefs
    // cache updates synchronously, so the read-modify-write stays atomic.
    _recentFilesCache = null;
    if (nextRaw == null) {
      unawaited(_prefs.remove(_kRecentFiles));
    } else {
      unawaited(_prefs.setString(_kRecentFiles, nextRaw));
    }
    _pruneBookmarksToList(pruned);
    if (notifyListeners) {
      this.notifyListeners();
    }
    return true;
  }

  void clearRecentFiles() {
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
      if (resolved.stale && refreshed != null && refreshed.isNotEmpty) {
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
