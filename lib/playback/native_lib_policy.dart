/// Native media versions accepted by Dacx runtime and release proof.
///
/// The provider build release number is tracked separately in `.libmpv`; these
/// values are the versions reported by the loaded libmpv at runtime.
abstract final class NativeLibPolicy {
  static const pinnedFfmpegVersion = '9.0.2';
  static const pinnedMpvVersion = '0.42.0';

  static bool acceptsRuntime({
    required String? ffmpegVersion,
    required String? mpvVersion,
    required String os,
  }) => acceptsFfmpeg(ffmpegVersion, os: os) && acceptsMpv(mpvVersion, os: os);

  static bool acceptsFfmpeg(String? version, {required String os}) {
    final suffix = os == 'macos' ? r'(?:-dirty)?' : '';
    final escaped = pinnedFfmpegVersion.replaceAll('.', r'\.');
    final end = String.fromCharCode(36);
    return RegExp('^n?$escaped$suffix$end').hasMatch(version?.trim() ?? '');
  }

  static bool acceptsMpv(String? version, {required String os}) {
    final suffix = os == 'macos' ? r'(?:-dirty)?' : '';
    final escaped = pinnedMpvVersion.replaceAll('.', r'\.');
    final end = String.fromCharCode(36);
    return RegExp('^mpv v$escaped$suffix$end').hasMatch(version?.trim() ?? '');
  }
}
