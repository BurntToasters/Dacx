part of '../settings_service.dart';

mixin _SettingsPaths on _SettingsHost {
  @override
  bool _isSafeDirectoryPath(String value) {
    if (value.contains('\u0000')) return false;
    final segments = value.replaceAll('\\', '/').split('/');
    return !segments.any((s) => s == '..');
  }

  /// Looser variant of [_isSafeDirectoryPath] for individual file paths
  /// stored in recents / resume-position records. Files come and go on
  /// disk so we don't gate on existence here, but we still reject obvious
  /// path-traversal payloads and embedded NULs to keep the JSON store
  /// hygienic.
  @override
  bool _isSafeFilePath(String value) {
    if (value.isEmpty) return false;
    if (value.contains('\u0000')) return false;
    final uri = Uri.tryParse(value);
    if (uri != null &&
        uri.hasScheme &&
        (uri.scheme == 'http' || uri.scheme == 'https')) {
      return PlayableSource.isSupportedUrl(value) &&
          PlayableSource.isDisplaySafeUrl(value);
    }
    if (PlayableSource.isSupportedUrl(value)) {
      return PlayableSource.isDisplaySafeUrl(value);
    }
    final segments = value.replaceAll('\\', '/').split('/');
    if (segments.any((s) => s == '..')) return false;
    return true;
  }
}
