import 'dart:io';

class OpenFileRequest {
  final String path;
  final String? bookmark;
  const OpenFileRequest({required this.path, this.bookmark});
}

/// Path normalization and error classification for open-file / drag-drop flows.
abstract final class PlayerPathUtils {
  static const audioExtensions = {
    'mp3',
    'flac',
    'wav',
    'ogg',
    'aac',
    'm4a',
    'wma',
    'opus',
    'ape',
    'alac',
    'aiff',
    'aif',
    'wv',
    'mpc',
    'm4b',
    'oga',
    'mka',
    'ac3',
    'eac3',
    'dts',
    'amr',
    'weba',
  };

  static const videoExtensions = {
    'mp4',
    'mkv',
    'avi',
    'webm',
    'mov',
    'wmv',
    'flv',
    'm4v',
    'ts',
    'm2ts',
    'mts',
    'mpg',
    'mpeg',
    'vob',
    'ogv',
    'm3u8',
    '3gp',
    'f4v',
  };

  static const supportedExtensions = {...audioExtensions, ...videoExtensions};

  static final _uriScheme = RegExp(r'^([a-zA-Z][a-zA-Z0-9+.-]*):');

  /// True when the first two characters are each `/` or `\`, in any mix
  /// (`\\server\share`, `//server/share`, `/\host\share`). `//` and POSIX
  /// `///` paths are not UNC. Device paths are caught by [isUnsafeOpenPath].
  static bool isUncPath(String path) {
    final trimmed = path.trim();
    if (trimmed.length < 2) return false;
    if (!_isSlash(trimmed[0]) || !_isSlash(trimmed[1])) return false;
    return trimmed != '//' && !trimmed.startsWith('///');
  }

  static bool _isSlash(String ch) => ch == '/' || ch == r'\';

  static bool _isDeviceNamespacePath(String path) {
    final normalized = path.replaceAll('/', r'\').toLowerCase();
    if (normalized.startsWith(r'\\?\unc\')) return false;
    return normalized.startsWith(r'\\?\') || normalized.startsWith(r'\\.\');
  }

  /// Rejects paths that must never be handed to the media engine from IPC /
  /// Open With (UNC → NTLM / remote decoder surface, mpv protocol URIs).
  static bool isUnsafeOpenPath(String path, {bool allowUnc = false}) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return true;
    if (trimmed.contains('\x00')) return true;
    if (isUncPath(trimmed)) {
      return !allowUnc || _isDeviceNamespacePath(trimmed);
    }
    final schemeMatch = _uriScheme.firstMatch(trimmed);
    if (schemeMatch != null) {
      final scheme = schemeMatch.group(1)!.toLowerCase();
      // Windows drive letter (`C:`) is a single-letter scheme.
      if (scheme.length == 1) return false;
      // `file:` is decoded by [normalizeDropPath] / [coerceOpenRequest].
      if (scheme == 'file') return false;
      // Stream URLs are opened via [PlayableSource.url], not mpv protocols.
      if (scheme == 'http' || scheme == 'https') {
        try {
          if (Uri.parse(trimmed).userInfo.isNotEmpty) return true;
        } catch (_) {
          return true;
        }
        return false;
      }
      return true;
    }
    return false;
  }

  /// Coerces platform bridge payloads to a trimmed path string.
  static String? coerceOpenPath(Object? value) {
    return coerceOpenRequest(value)?.path;
  }

  /// Coerces platform bridge payloads to path plus optional native bookmark.
  static OpenFileRequest? coerceOpenRequest(Object? value) {
    if (value is String) {
      final trimmed = PlayerPathUtils.normalizeDropPath(
        value.trim(),
        windows: Platform.isWindows,
      ).trim();
      if (trimmed.isEmpty) return null;
      if (isUnsafeOpenPath(trimmed)) return null;
      return OpenFileRequest(path: trimmed);
    }
    if (value is Map) {
      final rawPath = value['path'];
      if (rawPath is! String) return null;
      final path = PlayerPathUtils.normalizeDropPath(
        rawPath.trim(),
        windows: Platform.isWindows,
      ).trim();
      if (path.isEmpty) return null;
      if (isUnsafeOpenPath(path)) return null;
      final rawBookmark = value['bookmark'];
      final bookmark = rawBookmark is String && rawBookmark.trim().isNotEmpty
          ? rawBookmark.trim()
          : null;
      return OpenFileRequest(path: path, bookmark: bookmark);
    }
    return null;
  }

  /// Decodes `file://` URIs from drag-and-drop payloads.
  static String normalizeDropPath(String raw, {required bool windows}) {
    final trimmed = raw.trim();
    if (!trimmed.toLowerCase().startsWith('file:')) return trimmed;
    try {
      return Uri.parse(trimmed).toFilePath(windows: windows);
    } catch (_) {
      return trimmed;
    }
  }

  static bool isAudioExtension(String ext) =>
      audioExtensions.contains(ext.toLowerCase());

  static bool isVideoExtension(String ext) =>
      videoExtensions.contains(ext.toLowerCase());

  static bool isSupportedExtension(String ext) =>
      supportedExtensions.contains(ext.toLowerCase());

  static bool isPermissionDeniedError(Object error) {
    final lower = error.toString().toLowerCase();
    if (lower.contains('permission denied') ||
        lower.contains('access is denied') ||
        lower.contains('operation not permitted')) {
      return true;
    }
    if (error is FileSystemException) {
      final code = error.osError?.errorCode;
      if (code == 1 || code == 5 || code == 13) {
        return true;
      }
    }
    return false;
  }
}
