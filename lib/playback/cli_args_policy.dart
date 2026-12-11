import '../models/playable_source.dart';
import 'player_path_utils.dart';

/// Pure rules for command-line file arguments (Open With, Linux `%U`).
abstract final class CliArgsPolicy {
  static final _fileUri = RegExp(r'^file:', caseSensitive: false);
  static final _schemeUrl = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://');
  static final _driveLetterPath = RegExp(r'^[a-zA-Z]:[\\/]');

  /// Returns every textually valid argument in the order given, capped at
  /// [maxItems], without touching the filesystem.
  ///
  /// Uses the same rules as [parse] but leaves existence checks to the
  /// asynchronous source-load pipeline, which probes off the UI isolate.
  /// Startup can therefore show its shell before a stale mount answers a stat.
  static List<String> sanitize(
    List<String> args, {
    required bool isWindows,
    required String newInstanceFlag,
    int? maxItems,
  }) {
    final result = <String>[];
    for (final raw in args) {
      if (maxItems != null && result.length >= maxItems) break;
      final value = _sanitizeArgument(
        raw,
        isWindows: isWindows,
        newInstanceFlag: newInstanceFlag,
      );
      if (value != null) result.add(value);
    }
    return result;
  }

  /// Returns every valid argument in the order given, capped at [maxItems].
  ///
  /// Blank arguments, options (leading `-`) and [newInstanceFlag] are skipped.
  /// Matching surrounding quotes are stripped and `file:` URIs become paths.
  /// Supported http(s) URLs pass as-is. Other `scheme://` values are rejected.
  /// Colon values are rejected on Windows unless they start with a drive letter.
  static List<String> parse(
    List<String> args, {
    required bool isWindows,
    required bool Function(String path) fileExists,
    required String newInstanceFlag,
    int? maxItems,
  }) {
    final result = <String>[];
    for (final raw in args) {
      if (maxItems != null && result.length >= maxItems) break;
      final value = _sanitizeArgument(
        raw,
        isWindows: isWindows,
        newInstanceFlag: newInstanceFlag,
      );
      if (value == null) continue;
      if (PlayableSource.isSupportedUrl(value) || fileExists(value)) {
        result.add(value);
      }
    }
    return result;
  }

  /// Textual acceptance only. Unsafe paths are refused before any caller can
  /// stat them; returns null when [raw] must not reach playback or the disk.
  static String? _sanitizeArgument(
    String raw, {
    required bool isWindows,
    required String newInstanceFlag,
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.startsWith('-')) return null;
    if (trimmed == newInstanceFlag) return null;

    var value = _stripQuotes(trimmed);
    if (value.isEmpty) return null;

    if (_fileUri.hasMatch(value)) {
      try {
        value = Uri.parse(value).toFilePath(windows: isWindows);
      } catch (_) {
        return null;
      }
    }
    if (PlayableSource.isSupportedUrl(value)) return value;
    if (_schemeUrl.hasMatch(value)) return null;
    // Refusing playback later cannot undo the network access from a stat.
    final safetyPath = isWindows ? value.replaceAll('/', r'\') : value;
    if (value.contains('\x00') || PlayerPathUtils.isUncPath(safetyPath)) {
      return null;
    }
    if (isWindows && value.contains(':') && !_driveLetterPath.hasMatch(value)) {
      return null;
    }
    return value;
  }

  static String _stripQuotes(String value) {
    if (value.length >= 2 &&
        ((value.startsWith('"') && value.endsWith('"')) ||
            (value.startsWith("'") && value.endsWith("'")))) {
      return value.substring(1, value.length - 1).trim();
    }
    return value;
  }
}
