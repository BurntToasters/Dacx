/// Builds the window title and title bar text from the current media title.
abstract final class WindowTitlePolicy {
  static const appName = 'Dacx';
  static const maxLength = 120;
  static const _ellipsis = '…';

  /// Returns [appName] without media, otherwise `format(mediaTitle)`.
  ///
  /// The media part is cut with an ellipsis so the whole string stays within
  /// [maxLength] characters.
  static String title({
    required String appName,
    required String? mediaTitle,
    required String Function(String) format,
  }) {
    final media = mediaTitle?.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
    if (media.isEmpty) return appName;
    final full = format(media);
    if (full.length <= maxLength) return full;
    final overhead = format('').length;
    final room = maxLength - overhead - _ellipsis.length;
    if (room < 1) return appName;
    final kept = StringBuffer();
    for (final rune in media.runes) {
      final char = String.fromCharCode(rune);
      if (kept.length + char.length > room) break;
      kept.write(char);
    }
    return format('$kept$_ellipsis');
  }
}
