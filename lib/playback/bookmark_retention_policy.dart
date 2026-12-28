/// Rules for keeping macOS security-scoped bookmarks that cover a directory
/// of files, not only exact recents keys.
abstract final class BookmarkRetentionPolicy {
  static String normalize(String path) {
    var value = path.trim().replaceAll('\\', '/');
    while (value.length > 1 && value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  /// POSIX spelling normalization that keeps backslashes literal. macOS file
  /// names may contain `\`, so path rebasing must not turn `AC\DC.mp4` into a
  /// subdirectory. Covering checks keep using [normalize].
  static String normalizePosix(String path) {
    var value = path.trim();
    while (value.length > 1 && value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  /// True when [directory] is [file] or a parent of [file].
  static bool isCoveringDirectory(String directory, String file) {
    final dir = normalize(directory);
    final path = normalize(file);
    if (dir.isEmpty || path.isEmpty) return false;
    if (path == dir) return true;
    return path.startsWith('$dir/');
  }

  /// Same rule as [shouldKeepKey] for many keys against one set of paths that
  /// already went through [normalize]. Exact matches cost one lookup, so only
  /// directory keys scan the set.
  static bool coversAnyNormalized(String bookmarkKey, Set<String> keepPaths) {
    final dir = normalize(bookmarkKey);
    if (dir.isEmpty) return false;
    if (keepPaths.contains(dir)) return true;
    final prefix = '$dir/';
    return keepPaths.any((path) => path.startsWith(prefix));
  }

  static bool shouldKeepKey(String bookmarkKey, Iterable<String> keepPaths) {
    final key = bookmarkKey.trim();
    if (key.isEmpty) return false;
    for (final keep in keepPaths) {
      if (keep.trim().isEmpty) continue;
      if (isCoveringDirectory(key, keep)) return true;
    }
    return false;
  }

  /// Exact key if present, otherwise the longest covering directory key.
  static String? coveringKey(String filePath, Iterable<String> bookmarkKeys) {
    final path = filePath.trim();
    if (path.isEmpty) return null;
    String? best;
    for (final raw in bookmarkKeys) {
      final key = raw.trim();
      if (key.isEmpty) continue;
      if (normalize(key) == normalize(path)) return key;
      if (isCoveringDirectory(key, path)) {
        if (best == null || key.length > best.length) best = key;
      }
    }
    return best;
  }
}
